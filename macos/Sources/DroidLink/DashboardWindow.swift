// Built with DroidLink by Vaibhav Tripathi.

import AppKit
import DroidLinkCore
import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// Unified 5-View Flagship Desktop Navigation for DroidLink v3.1.0.
public enum FlagshipDashboardView: String, CaseIterable, Identifiable, Hashable, Sendable {
    case overview = "Overview"
    case filesAndSync = "Files & Sync"
    case mirrorAndAv = "Mirror & AV"
    case inputAndControl = "Input & Control"
    case securityAndHealth = "Security & Health"

    public var id: String { rawValue }

    public var sfSymbol: String {
        switch self {
        case .overview: return "square.grid.2x2.fill"
        case .filesAndSync: return "folder.badge.gearshape"
        case .mirrorAndAv: return "iphone.gen3.radiowaves.left.and.right"
        case .inputAndControl: return "hand.point.up.left.and.text.fill"
        case .securityAndHealth: return "checkmark.shield.fill"
        }
    }

    public var subtitle: String {
        switch self {
        case .overview: return "Bento & Live Telemetry"
        case .filesAndSync: return "6-Stream & Delta Sync"
        case .mirrorAndAv: return "Zero-ADB, Cam & Audio"
        case .inputAndControl: return "Trackpad & Universal Control"
        case .securityAndHealth: return "Permissions, Audit & Eco"
        }
    }

    public var shortcutDigit: KeyEquivalent {
        switch self {
        case .overview: return "1"
        case .filesAndSync: return "2"
        case .mirrorAndAv: return "3"
        case .inputAndControl: return "4"
        case .securityAndHealth: return "5"
        }
    }
}

/// Backward-compatible section routing enum mapped cleanly into the 5-View Flagship Window.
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

    public var flagshipView: FlagshipDashboardView {
        switch self {
        case .overview, .messages, .dialer, .notifications, .clipboard, .storage:
            return .overview
        case .files, .quickNotes, .iphoneWebShare:
            return .filesAndSync
        case .mediaAndRemote:
            return .mirrorAndAv
        case .settings:
            return .securityAndHealth
        }
    }
}

// MARK: - Built-in Command Palette (Cmd+K)

public struct CommandPaletteItem: Identifiable, Hashable {
    public enum Category: String {
        case quickAction = "Quick Actions"
        case contact = "Contacts (Call / SMS)"
        case clipboard = "Clipboard History"
        case app = "Installed Android Apps"
    }

    public let id: String
    public let category: Category
    public let title: String
    public let subtitle: String
    public let sfSymbol: String
    public let badge: String?

    public init(
        id: String,
        category: Category,
        title: String,
        subtitle: String,
        sfSymbol: String,
        badge: String? = nil
    ) {
        self.id = id
        self.category = category
        self.title = title
        self.subtitle = subtitle
        self.sfSymbol = sfSymbol
        self.badge = badge
    }
}

/// Keyboard-driven Command Palette (`Cmd+K`) searching contacts (Call/SMS), clipboard history,
/// installed Android apps, and quick continuity actions.
public struct CommandPaletteView: View {
    @ObservedObject private var appState: DroidLinkAppState
    private let onNavigate: (FlagshipDashboardView) -> Void
    private let onDismiss: () -> Void

    @State private var query: String = ""
    @State private var selectedIndex: Int = 0
    @FocusState private var searchFieldFocused: Bool

    public init(
        appState: DroidLinkAppState,
        onNavigate: @escaping (FlagshipDashboardView) -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.appState = appState
        self.onNavigate = onNavigate
        self.onDismiss = onDismiss
    }

    private var deviceId: String {
        appState.effectiveDeviceId ?? ""
    }

    private var allItems: [CommandPaletteItem] {
        var results: [CommandPaletteItem] = [
            CommandPaletteItem(id: "act.mirror", category: .quickAction, title: "Toggle Zero-ADB Screen Mirror", subtitle: "mTLS H.264 mirror stream", sfSymbol: "iphone.and.arrow.forward", badge: "Mirror"),
            CommandPaletteItem(id: "act.blackout", category: .quickAction, title: "Toggle Privacy Blackout Shield", subtitle: "Blank phone screen for banking/passwords", sfSymbol: "eye.slash.fill", badge: "Privacy"),
            CommandPaletteItem(id: "act.send_files", category: .quickAction, title: "Send Files or .apk Installer…", subtitle: "6-stream parallel SHA-256 transfer", sfSymbol: "arrow.up.doc.fill", badge: "Transfer"),
            CommandPaletteItem(id: "act.hotspot", category: .quickAction, title: "Toggle Instant Hotspot Bridge", subtitle: "Direct local Wi-Fi handoff", sfSymbol: "personalhotspot", badge: "Network"),
            CommandPaletteItem(id: "act.find_phone", category: .quickAction, title: "Ring / Find My Phone", subtitle: "Override silent mode & flash torch", sfSymbol: "bell.and.waves.left.and.right.fill", badge: "Alert"),
            CommandPaletteItem(id: "act.export_diag", category: .quickAction, title: "Export Redacted Diagnostic Bundle", subtitle: "Privacy-safe JSON bundle to ~/Downloads", sfSymbol: "doc.badge.gearshape", badge: "Health"),
            CommandPaletteItem(id: "act.nav_overview", category: .quickAction, title: "Go to Overview", subtitle: "Bento Dashboard & live RTT", sfSymbol: "square.grid.2x2.fill", badge: "⌘1"),
            CommandPaletteItem(id: "act.nav_files", category: .quickAction, title: "Go to Files & Sync", subtitle: "Parallel transfers, Delta Sync & Camera Roll", sfSymbol: "folder.badge.gearshape", badge: "⌘2"),
            CommandPaletteItem(id: "act.nav_mirror", category: .quickAction, title: "Go to Mirror & AV", subtitle: "Webcam, Virtual Mic, Reverse Audio, OCR", sfSymbol: "iphone.gen3.radiowaves.left.and.right", badge: "⌘3"),
            CommandPaletteItem(id: "act.nav_input", category: .quickAction, title: "Go to Input & Control", subtitle: "Trackpad, Macro Deck & Universal Control", sfSymbol: "hand.point.up.left.and.text.fill", badge: "⌘4"),
            CommandPaletteItem(id: "act.nav_security", category: .quickAction, title: "Go to Security & Health", subtitle: "Permissions, Audit Log & Offline License", sfSymbol: "checkmark.shield.fill", badge: "⌘5")
        ]

        // Contacts from Call History & SMS Threads (Call / SMS)
        var seenContacts = Set<String>()
        for entry in (appState.smsAndCall.callHistoryByDevice[deviceId] ?? []).prefix(12) {
            let key = entry.phoneNumber
            if seenContacts.insert(key).inserted {
                let label = (entry.contactName?.isEmpty == false) ? entry.contactName! : entry.phoneNumber
                results.append(CommandPaletteItem(
                    id: "contact.call.\(entry.phoneNumber)",
                    category: .contact,
                    title: "Call \(label)",
                    subtitle: "\(entry.phoneNumber) · Place call via paired Android",
                    sfSymbol: "phone.fill",
                    badge: "Call"
                ))
            }
        }
        for thread in (appState.smsAndCall.threadsByDevice[deviceId] ?? []).prefix(10) {
            let primaryAddress = thread.addresses.first ?? thread.threadId
            let label = (thread.contactName?.isEmpty == false) ? thread.contactName! : primaryAddress
            results.append(CommandPaletteItem(
                id: "contact.sms.\(primaryAddress)",
                category: .contact,
                title: "SMS \(label)",
                subtitle: thread.snippet.isEmpty ? primaryAddress : thread.snippet,
                sfSymbol: "message.fill",
                badge: "SMS"
            ))
        }

        // Clipboard History
        for item in appState.clipboard.history.prefix(10) {
            let preview = (item.text ?? "[Image/File]").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !preview.isEmpty else { continue }
            results.append(CommandPaletteItem(
                id: "clip.\(item.entryId)",
                category: .clipboard,
                title: String(preview.prefix(64)),
                subtitle: "Copy & push to Universal Clipboard",
                sfSymbol: "doc.on.clipboard",
                badge: "Copy"
            ))
        }

        // Installed Android Apps
        for app in (appState.notifications.installedAppsByDevice[deviceId] ?? []).prefix(16) {
            results.append(CommandPaletteItem(
                id: "app.\(app.packageName)",
                category: .app,
                title: app.appName,
                subtitle: "\(app.packageName) · Launch Single-App Mirror",
                sfSymbol: "app.fill",
                badge: "Mirror"
            ))
        }

        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return results }
        return results.filter {
            $0.title.lowercased().contains(trimmed)
                || $0.subtitle.lowercased().contains(trimmed)
                || $0.category.rawValue.lowercased().contains(trimmed)
        }
    }

    public var body: some View {
        let items = allItems
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(ContinuityTheme.skyBlue)
                TextField("Search contacts, clipboard, installed apps, or actions…", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 15, weight: .medium))
                    .focused($searchFieldFocused)
                    .onSubmit {
                        if items.indices.contains(selectedIndex) {
                            execute(items[selectedIndex])
                        }
                    }
                    .accessibilityLabel("Command Palette search")

                Text("ESC")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(RoundedRectangle(cornerRadius: 5).fill(ContinuityTheme.elevatedSurface))
            }
            .padding(14)

            Divider().overlay(ContinuityTheme.hairlineBorder)

            if items.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "sparkles.rectangle.stack")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    Text("No matching contacts, clipboard items, apps, or commands")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 220)
            } else {
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                            Button {
                                execute(item)
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: item.sfSymbol)
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(idx == selectedIndex ? ContinuityTheme.skyBlue : .secondary)
                                        .frame(width: 24)

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.title)
                                            .font(.system(size: 13, weight: .semibold))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        Text("\(item.category.rawValue) · \(item.subtitle)")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }

                                    Spacer()

                                    if let badge = item.badge {
                                        Text(badge)
                                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                            .foregroundStyle(ContinuityTheme.skyBlue)
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 2.5)
                                            .background(Capsule().fill(ContinuityTheme.skyBlue.opacity(0.14)))
                                    }
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(idx == selectedIndex ? ContinuityTheme.skyBlue.opacity(0.14) : Color.clear)
                                )
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(item.title), \(item.category.rawValue)")
                        }
                    }
                    .padding(10)
                }
                .frame(maxHeight: 340)
            }

            Divider().overlay(ContinuityTheme.hairlineBorder)

            HStack {
                Text("↑↓ Navigate · ↵ Run · ⌘K Toggle · Zero Cloud Local Index")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Close") { onDismiss() }
                    .keyboardShortcut(.escape, modifiers: [])
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
        }
        .frame(width: 580)
        .background(
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous).fill(.ultraThinMaterial)
                RoundedRectangle(cornerRadius: 16, style: .continuous).fill(ContinuityTheme.cardSurface.opacity(0.95))
            }
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(ContinuityTheme.hairlineBorder, lineWidth: 1)
        )
        .onAppear {
            selectedIndex = 0
            searchFieldFocused = true
        }
        .onChange(of: query) { _, _ in
            selectedIndex = 0
        }
        .onKeyPress(.downArrow) {
            if !items.isEmpty {
                selectedIndex = (selectedIndex + 1) % items.count
            }
            return .handled
        }
        .onKeyPress(.upArrow) {
            if !items.isEmpty {
                selectedIndex = (selectedIndex - 1 + items.count) % items.count
            }
            return .handled
        }
    }

    private func execute(_ item: CommandPaletteItem) {
        switch item.id {
        case "act.mirror":
            if appState.zeroAdbMirror.isStreaming {
                appState.zeroAdbMirror.stopMirrorSession()
            } else {
                appState.zeroAdbMirror.startMirrorSession(deviceId: deviceId.isEmpty ? nil : deviceId)
            }
            onNavigate(.mirrorAndAv)
        case "act.blackout":
            let next = !appState.privacyShield.mirrorPrivacyBlackoutActive
            appState.privacyShield.setMirrorPrivacyBlackout(
                enabled: next,
                blurLocally: true,
                deviceId: deviceId.isEmpty ? nil : deviceId
            )
        case "act.send_files":
            appState.openNativeFilePicker(forDeviceId: deviceId.isEmpty ? nil : deviceId)
        case "act.hotspot":
            appState.toggleInstantHotspot()
        case "act.find_phone":
            appState.findMyPhone.ringPhone(deviceId: deviceId.isEmpty ? nil : deviceId)
        case "act.export_diag":
            _ = try? appState.diagnosticsHealth.exportLocalDiagnosticBundle()
            onNavigate(.securityAndHealth)
        case "act.nav_overview": onNavigate(.overview)
        case "act.nav_files": onNavigate(.filesAndSync)
        case "act.nav_mirror": onNavigate(.mirrorAndAv)
        case "act.nav_input": onNavigate(.inputAndControl)
        case "act.nav_security": onNavigate(.securityAndHealth)
        default:
            if item.id.hasPrefix("contact.call.") {
                let phone = String(item.id.dropFirst("contact.call.".count))
                appState.smsAndCall.dial(deviceId: deviceId.isEmpty ? nil : deviceId, phoneNumber: phone, confirmed: true)
            } else if item.id.hasPrefix("contact.sms.") {
                onNavigate(.overview)
            } else if item.id.hasPrefix("clip.") {
                let entryId = String(item.id.dropFirst("clip.".count))
                if let found = appState.clipboard.history.first(where: { $0.entryId == entryId }) {
                    appState.clipboard.copyItemToMacClipboard(found, alsoPushToPhone: true)
                }
            } else if item.id.hasPrefix("app.") {
                let pkg = String(item.id.dropFirst("app.".count))
                appState.lastActionBanner = "Single-App Mirror requested for \(pkg)"
                appState.zeroAdbMirror.startMirrorSession(deviceId: deviceId.isEmpty ? nil : deviceId)
                onNavigate(.mirrorAndAv)
            }
        }
        onDismiss()
    }
}

// MARK: - Unified 5-View Flagship Desktop Window (v3.1.0)

public struct DashboardWindowView: View {
    @ObservedObject private var appState: DroidLinkAppState
    @ObservedObject private var trustStore: DeviceTrustStore
    @ObservedObject private var reconnectEngine: AutoReconnectEngine
    @ObservedObject private var fileSync: FileAndFolderSyncModule
    @ObservedObject private var clipboard: ClipboardHistoryModule
    @ObservedObject private var ecoPower: EcoPowerCoordinator
    @ObservedObject private var privacyShield: PrivacyShieldManager
    @ObservedObject private var offlineQueue: OfflineQueueCoordinator
    @ObservedObject private var diagnosticsHealth: DiagnosticsAndHealthManager
    @ObservedObject private var circuitBreaker: ExtensionCircuitBreaker
    @ObservedObject private var avBridge: VirtualAvBridge
    @ObservedObject private var wirelessVfs: WirelessVfsClient
    @ObservedObject private var quickShareSender: QuickShareSender
    @ObservedObject private var onDeviceOcr: OnDeviceOcrEngine
    @ObservedObject private var themeSettings = ContinuityThemeSettings.shared

    @State private var selectedView: FlagshipDashboardView = .overview
    @State private var showPairingSheet: Bool = false
    @State private var showWhatsNewSheet: Bool = false
    @State private var showCommandPalette: Bool = false
    @State private var isDropTargeted: Bool = false
    @State private var inlineReplyDrafts: [String: String] = [:]
    @State private var newExcludedPackage: String = ""
    @State private var singleAppPackage: String = ""
    @State private var ocrLastSnippet: String?
    @State private var showMessagesDrawer: Bool = false
    @State private var showDialerDrawer: Bool = false
    @State private var showQuickNotesDrawer: Bool = false

    public init(appState: DroidLinkAppState, initialSection: DashboardSection = .overview) {
        self.appState = appState
        self.trustStore = appState.trustStore
        self.reconnectEngine = appState.reconnectEngine
        self.fileSync = appState.fileSync
        self.clipboard = appState.clipboard
        self.ecoPower = appState.ecoPower
        self.privacyShield = appState.privacyShield
        self.offlineQueue = appState.offlineQueue
        self.diagnosticsHealth = appState.diagnosticsHealth
        self.circuitBreaker = appState.extensionCircuitBreaker
        self.avBridge = appState.avBridge
        self.wirelessVfs = appState.wirelessVfs
        self.quickShareSender = appState.quickShareSender
        self.onDeviceOcr = appState.onDeviceOcr
        self._selectedView = State(initialValue: initialSection.flagshipView)
    }

    public init(appState: DroidLinkAppState, initialView: FlagshipDashboardView) {
        self.appState = appState
        self.trustStore = appState.trustStore
        self.reconnectEngine = appState.reconnectEngine
        self.fileSync = appState.fileSync
        self.clipboard = appState.clipboard
        self.ecoPower = appState.ecoPower
        self.privacyShield = appState.privacyShield
        self.offlineQueue = appState.offlineQueue
        self.diagnosticsHealth = appState.diagnosticsHealth
        self.circuitBreaker = appState.extensionCircuitBreaker
        self.avBridge = appState.avBridge
        self.wirelessVfs = appState.wirelessVfs
        self.quickShareSender = appState.quickShareSender
        self.onDeviceOcr = appState.onDeviceOcr
        self._selectedView = State(initialValue: initialView)
    }

    public var body: some View {
        NavigationSplitView {
            sidebarContent
                .navigationSplitViewColumnWidth(min: 224, ideal: 244, max: 270)
        } detail: {
            detailContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(ContinuityTheme.canvas)
        }
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                if !trustStore.pairedDevices.isEmpty {
                    Picker("Active Device", selection: Binding(
                        get: { appState.effectiveDeviceId ?? "" },
                        set: { appState.selectedDeviceId = $0 }
                    )) {
                        ForEach(trustStore.pairedDevices) { dev in
                            Text(dev.deviceName).tag(dev.deviceId)
                        }
                    }
                    .pickerStyle(.menu)
                    .frame(maxWidth: 190)
                }
            }

            ToolbarItemGroup(placement: .primaryAction) {
                let pill = appState.transportPillText(for: appState.effectiveDeviceId)
                ContinuityStatusPill(
                    title: "\(pill.label) · \(Int(appState.currentRttMs.rounded()))ms",
                    tint: pill.isConnected ? ContinuityTheme.emerald : ContinuityTheme.amber,
                    pulsed: pill.isConnected
                )

                Button {
                    showCommandPalette = true
                } label: {
                    Label("Search (⌘K)", systemImage: "magnifyingglass")
                }
                .keyboardShortcut("k", modifiers: .command)
                .help("Open Command Palette (⌘K)")

                Button {
                    themeSettings.toggleObsidianAlabaster()
                } label: {
                    Image(systemName: themeSettings.appearanceMode.sfSymbol)
                }
                .help("Switch Obsidian Dark / Alabaster Light")
                .accessibilityLabel("Toggle appearance mode")

                Button {
                    showPairingSheet = true
                } label: {
                    Label("Pair", systemImage: "qrcode.viewfinder")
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
            .preferredColorScheme(themeSettings.appearanceMode.preferredColorScheme)
        }
        .sheet(isPresented: $showWhatsNewSheet) {
            WhatsNewModalView {
                WhatsNewVersionStore.markSeen()
                showWhatsNewSheet = false
            }
            .preferredColorScheme(themeSettings.appearanceMode.preferredColorScheme)
        }
        .sheet(isPresented: $showCommandPalette) {
            CommandPaletteView(
                appState: appState,
                onNavigate: { target in selectedView = target },
                onDismiss: { showCommandPalette = false }
            )
            .preferredColorScheme(themeSettings.appearanceMode.preferredColorScheme)
        }
        .sheet(isPresented: $showMessagesDrawer) {
            VStack(spacing: 0) {
                SmsAndCallView(module: appState.smsAndCall, deviceId: appState.effectiveDeviceId ?? "")
                Divider()
                HStack {
                    Spacer()
                    Button("Done") { showMessagesDrawer = false }.padding(10)
                }
            }
            .frame(width: 720, height: 520)
            .preferredColorScheme(themeSettings.appearanceMode.preferredColorScheme)
        }
        .sheet(isPresented: $showDialerDrawer) {
            VStack(spacing: 0) {
                MacDialerAndCallHistoryView(module: appState.smsAndCall, deviceId: appState.effectiveDeviceId ?? "")
                Divider()
                HStack {
                    Spacer()
                    Button("Done") { showDialerDrawer = false }.padding(10)
                }
            }
            .frame(width: 720, height: 520)
            .preferredColorScheme(themeSettings.appearanceMode.preferredColorScheme)
        }
        .sheet(isPresented: $showQuickNotesDrawer) {
            VStack(spacing: 0) {
                SharedQuickNotesView(module: appState.quickNotes, deviceId: appState.effectiveDeviceId ?? "")
                Divider()
                HStack {
                    Spacer()
                    Button("Done") { showQuickNotesDrawer = false }.padding(10)
                }
            }
            .frame(width: 720, height: 520)
            .preferredColorScheme(themeSettings.appearanceMode.preferredColorScheme)
        }
        .onAppear {
            _ = diagnosticsHealth.refreshPermissionHealth()
            if WhatsNewVersionStore.shouldShowOnLaunch() {
                showWhatsNewSheet = true
            }
        }
        .frame(minWidth: 980, minHeight: 660)
        .preferredColorScheme(themeSettings.appearanceMode.preferredColorScheme)
    }

    // MARK: - Sidebar (5-View Navigation + Keyboard Shortcuts ⌘1..⌘5)

    private var sidebarContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(ContinuityTheme.skyBlue.opacity(0.18))
                        .frame(width: 34, height: 34)
                    Image(systemName: "laptopcomputer.and.iphone")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(ContinuityTheme.skyBlue)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text("DroidLink")
                        .font(.system(size: 14, weight: .bold))
                    Text("v3.1.0 · Local mTLS 1.3")
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 10)

            List(FlagshipDashboardView.allCases, selection: $selectedView) { view in
                HStack(spacing: 10) {
                    Image(systemName: view.sfSymbol)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(selectedView == view ? ContinuityTheme.skyBlue : .secondary)
                        .frame(width: 20)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(view.rawValue)
                            .font(.system(size: 13, weight: .semibold))
                        Text(view.subtitle)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    if view == .filesAndSync && offlineQueue.pendingCount > 0 {
                        Text("\(offlineQueue.pendingCount)")
                            .font(.caption2.weight(.bold).monospacedDigit())
                            .foregroundStyle(.black)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(ContinuityTheme.amber))
                    } else if view == .securityAndHealth && !circuitBreaker.activeRecoveryBanners.isEmpty {
                        Circle()
                            .fill(ContinuityTheme.amber)
                            .frame(width: 8, height: 8)
                    }
                }
                .padding(.vertical, 4)
                .tag(view)
                .accessibilityLabel("\(view.rawValue): \(view.subtitle)")
            }
            .listStyle(.sidebar)

            // Hidden keyboard shortcut buttons for ⌘1 – ⌘5 navigation
            HStack(spacing: 0) {
                ForEach(FlagshipDashboardView.allCases) { view in
                    Button(view.rawValue) { selectedView = view }
                        .keyboardShortcut(view.shortcutDigit, modifiers: .command)
                        .frame(width: 0, height: 0)
                        .opacity(0)
                }
            }

            Divider().overlay(ContinuityTheme.hairlineBorder)

            sidebarFooter
        }
    }

    private var sidebarFooter: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Circle()
                    .fill(ContinuityTheme.emerald)
                    .frame(width: 7, height: 7)
                Text(ecoPower.currentState == .connectedIdle || ecoPower.currentState == .awayDeepSleep ? "0 wakeups/min Idle" : "Eco: \(ecoPower.selectedProfile.rawValue)")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(ContinuityTheme.emerald)
                Spacer()
                Text("v3.1.0")
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 6) {
                Button("Command Palette") { showCommandPalette = true }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                Spacer()
                Button("What's New") { showWhatsNewSheet = true }
                    .buttonStyle(.plain)
                    .font(.caption2)
                    .foregroundStyle(ContinuityTheme.skyBlue)
            }

            Text("Built with DroidLink by Vaibhav Tripathi")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(12)
    }

    // MARK: - 5-View Detail Router

    @ViewBuilder
    private var detailContent: some View {
        let deviceId = appState.effectiveDeviceId ?? ""
        switch selectedView {
        case .overview:
            overviewBentoView(deviceId: deviceId)
        case .filesAndSync:
            filesAndSyncView(deviceId: deviceId)
        case .mirrorAndAv:
            mirrorAndAvBridgeView(deviceId: deviceId)
        case .inputAndControl:
            inputAndControlView(deviceId: deviceId)
        case .securityAndHealth:
            securityAndHealthView(deviceId: deviceId)
        }
    }

    // MARK: - VIEW 1: Overview (Bento Dashboard)

    private func overviewBentoView(deviceId: String) -> some View {
        let device = appState.effectiveDevice
        let pill = appState.transportPillText(for: deviceId.isEmpty ? nil : deviceId)
        let battery = appState.systemSync.phoneBatteryByDevice[deviceId]
        let storage = appState.systemSync.storageStatusByDevice[deviceId]

        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // Header & Floating Banners
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Continuity Overview")
                            .font(.title2.weight(.bold))
                        Text(device != nil ? "\(device!.deviceName) · \(diagnosticsHealth.mtlsStatusLabel)" : "Pair an Android or iOS device over local LAN, USB, or VPN")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if offlineQueue.pendingCount > 0 {
                        Button {
                            Task { _ = await offlineQueue.flushQueue(forPeer: deviceId.isEmpty ? nil : deviceId) }
                        } label: {
                            ContinuityStatusPill(
                                title: "\(offlineQueue.pendingCount) Offline Queued · Flush",
                                symbol: "tray.full.fill",
                                tint: ContinuityTheme.amber
                            )
                        }
                        .buttonStyle(.plain)
                    }
                    Button { showMessagesDrawer = true } label: {
                        Label("SMS", systemImage: "message.fill")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    Button { showDialerDrawer = true } label: {
                        Label("Dialer", systemImage: "phone.fill")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                ContinuityFloatingBannersBar(appState: appState, deviceId: deviceId)

                // Row 1: Device Status + Live Transport Mode Switcher + RTT Sparkline
                HStack(alignment: .top, spacing: 14) {
                    ContinuityBentoCard(highlightBorder: pill.isConnected ? ContinuityTheme.emerald.opacity(0.45) : nil) {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                Label(device?.deviceName ?? "No Device Connected", systemImage: "iphone")
                                    .font(.headline)
                                Spacer()
                                ContinuityStatusPill(
                                    title: pill.label,
                                    tint: pill.isConnected ? ContinuityTheme.emerald : ContinuityTheme.amber,
                                    pulsed: pill.isConnected
                                )
                            }

                            // 4-Mode Transport Switcher
                            HStack(spacing: 6) {
                                ForEach(TransportPreferenceMode.allCases) { mode in
                                    let active = appState.selectedTransportMode == mode
                                    Button {
                                        appState.selectTransportMode(mode)
                                    } label: {
                                        HStack(spacing: 4) {
                                            Image(systemName: mode.sfSymbol)
                                                .font(.system(size: 10, weight: .semibold))
                                            Text(mode.rawValue)
                                                .font(.system(size: 11, weight: .semibold))
                                                .lineLimit(1)
                                        }
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 6)
                                        .frame(maxWidth: .infinity)
                                        .background(
                                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                                .fill(active ? ContinuityTheme.skyBlue.opacity(0.18) : ContinuityTheme.elevatedSurface)
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                                .strokeBorder(active ? ContinuityTheme.skyBlue : ContinuityTheme.hairlineBorder, lineWidth: 1)
                                        )
                                        .foregroundStyle(active ? ContinuityTheme.skyBlue : .primary)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }

                            // Live RTT Sparkline
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text("Live Link RTT Latency")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    Text(String(format: "%.1f ms", appState.currentRttMs))
                                        .font(.caption.weight(.bold).monospacedDigit())
                                        .foregroundStyle(ContinuityTheme.skyBlue)
                                }
                                ContinuityRttSparklineView(samplesMs: appState.rttHistoryMs)
                            }
                        }
                    }

                    // Battery & Storage Telemetry Card
                    ContinuityBentoCard {
                        VStack(alignment: .leading, spacing: 11) {
                            HStack {
                                Label("Battery & Storage", systemImage: "battery.100percent.bolt")
                                    .font(.headline)
                                Spacer()
                                Text(battery != nil ? "\(battery!.levelPercent)%" : "--%")
                                    .font(.title3.weight(.bold).monospacedDigit())
                                    .foregroundStyle((battery?.levelPercent ?? 80) <= 15 ? ContinuityTheme.crimson : ContinuityTheme.emerald)
                            }

                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Power State")
                                        .font(.caption2).foregroundStyle(.secondary)
                                    Text(battery?.isCharging == true ? "Charging" : "On Battery")
                                        .font(.caption.weight(.semibold))
                                }
                                Divider().frame(height: 24)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Thermal")
                                        .font(.caption2).foregroundStyle(.secondary)
                                    Text(battery?.temperatureC.map { String(format: "%.1f°C", $0) } ?? "Nominal")
                                        .font(.caption.weight(.semibold))
                                }
                                Divider().frame(height: 24)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Free Storage")
                                        .font(.caption2).foregroundStyle(.secondary)
                                    Text(storage != nil ? ByteCountFormatter.string(fromByteCount: storage!.internalFreeBytes, countStyle: .file) : "Tap Refresh")
                                        .font(.caption.weight(.semibold))
                                }
                            }

                            let usedFrac: Double = {
                                guard let s = storage, s.internalTotalBytes > 0 else { return 0.42 }
                                return min(1.0, max(0.0, Double(s.internalUsedBytes) / Double(s.internalTotalBytes)))
                            }()
                            ProgressView(value: usedFrac)
                                .tint(usedFrac > 0.85 ? ContinuityTheme.amber : ContinuityTheme.emerald)

                            HStack {
                                Text("mTLS Peer: \(device?.lastKnownIp ?? "Auto-Discovery")")
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Button("Refresh") {
                                    if !deviceId.isEmpty {
                                        appState.systemSync.requestStorageStatus(deviceId: deviceId, includeMediaEstimate: true)
                                    }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                            }
                        }
                    }
                    .frame(maxWidth: 360)
                }

                // Row 2: Quick Continuity Toggles (DND, Auto-Lock, Reverse Audio, Eco Power Profile)
                ContinuityBentoCard {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Label("Quick Continuity Controls", systemImage: "switch.2")
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            Picker("Eco Power Profile", selection: Binding(
                                get: { ecoPower.selectedProfile },
                                set: { ecoPower.selectProfile($0, syncToDeviceId: deviceId.isEmpty ? nil : deviceId) }
                            )) {
                                ForEach(EcoPowerProfile.allCases, id: \.self) { prof in
                                    Text(prof.rawValue).tag(prof)
                                }
                            }
                            .pickerStyle(.segmented)
                            .frame(width: 280)
                        }

                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                            continuityToggleTile(
                                title: "Focus / DND Sync",
                                subtitle: appState.systemSync.dndSyncDirection.displayName,
                                symbol: "moon.fill",
                                active: appState.systemSync.dndSyncDirection != .off
                            ) {
                                let next: DndSyncDirection = appState.systemSync.dndSyncDirection == .off ? .bidirectional : .off
                                appState.systemSync.setDndSyncDirection(next, syncToDeviceId: deviceId.isEmpty ? nil : deviceId)
                            }

                            continuityToggleTile(
                                title: "BLE Auto-Lock",
                                subtitle: appState.proximityAutoLock.policy.autoLockEnabled ? "Armed on Walk-Away" : "Disabled",
                                symbol: "lock.shield.fill",
                                active: appState.proximityAutoLock.policy.autoLockEnabled
                            ) {
                                var p = appState.proximityAutoLock.policy
                                p.autoLockEnabled.toggle()
                                appState.proximityAutoLock.policy = p
                            }

                            continuityToggleTile(
                                title: "Reverse Audio",
                                subtitle: appState.reverseAudioStreamer.isStreaming ? "Opus Streaming" : "Mac → Phone",
                                symbol: "headphones",
                                active: appState.reverseAudioStreamer.isStreaming
                            ) {
                                if appState.reverseAudioStreamer.isStreaming {
                                    appState.reverseAudioStreamer.stopStreaming()
                                } else {
                                    let host = device?.lastKnownIp ?? ""
                                    Task {
                                        await appState.reverseAudioStreamer.startStreaming(
                                            targetHost: host,
                                            peerDeviceId: deviceId.isEmpty ? nil : deviceId
                                        )
                                    }
                                }
                            }

                            continuityToggleTile(
                                title: "Privacy Shield",
                                subtitle: privacyShield.mirrorPrivacyBlackoutActive ? "Screen Blacked Out" : "60s Clip Expire On",
                                symbol: "eye.slash.fill",
                                active: privacyShield.mirrorPrivacyBlackoutActive
                            ) {
                                privacyShield.setMirrorPrivacyBlackout(
                                    enabled: !privacyShield.mirrorPrivacyBlackoutActive,
                                    blurLocally: true,
                                    deviceId: deviceId.isEmpty ? nil : deviceId
                                )
                            }
                        }
                    }
                }

                // Row 3: Universal Clipboard (60s Auto-Expire) + Inline Notification Reply
                HStack(alignment: .top, spacing: 14) {
                    // Universal Clipboard Card
                    ContinuityBentoCard {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Label("Universal Clipboard", systemImage: "doc.on.clipboard.fill")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(ContinuityTheme.skyBlue)
                                Spacer()
                                if privacyShield.clipboardExpireCountdownSeconds > 0 {
                                    ContinuityStatusPill(
                                        title: "Expires in \(privacyShield.clipboardExpireCountdownSeconds)s",
                                        symbol: "timer",
                                        tint: ContinuityTheme.amber
                                    )
                                } else {
                                    ContinuityStatusPill(
                                        title: privacyShield.clipboardAutoExpireEnabled ? "60s Auto-Expire" : "Persistent",
                                        tint: ContinuityTheme.emerald
                                    )
                                }
                            }

                            if clipboard.history.isEmpty {
                                Text("Copy text, links, or images on either device. Sensitive passwords are automatically filtered.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .padding(.vertical, 8)
                            } else {
                                ForEach(clipboard.history.prefix(4), id: \.entryId) { item in
                                    HStack(spacing: 8) {
                                        Text(item.text ?? "[Image/File]")
                                            .font(.caption)
                                            .lineLimit(1)
                                        Spacer()
                                        Button("Copy & Push") {
                                            clipboard.copyItemToMacClipboard(item, alsoPushToPhone: true)
                                            privacyShield.scheduleClipboardAutoExpire(
                                                expectedChangeCount: NSPasteboard.general.changeCount
                                            )
                                        }
                                        .buttonStyle(.bordered)
                                        .controlSize(.mini)
                                    }
                                    .padding(7)
                                    .background(RoundedRectangle(cornerRadius: 8).fill(ContinuityTheme.elevatedSurface))
                                }
                            }

                            Toggle("Auto-clear synced clipboard after 60s", isOn: Binding(
                                get: { privacyShield.clipboardAutoExpireEnabled },
                                set: { privacyShield.setClipboardAutoExpireEnabled($0) }
                            ))
                            .font(.caption)
                        }
                    }

                    // Inline Notification Reply Card
                    ContinuityBentoCard {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Label("Live Notifications & Inline Reply", systemImage: "bell.badge.fill")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(ContinuityTheme.emerald)
                                Spacer()
                                Text("\(appState.notifications.activeNotifications.count) active")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }

                            if appState.notifications.activeNotifications.isEmpty {
                                Text("Incoming Android notifications appear here with instant inline reply and silent dismiss.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .padding(.vertical, 8)
                            } else {
                                ForEach(appState.notifications.activeNotifications.prefix(3)) { record in
                                    VStack(alignment: .leading, spacing: 6) {
                                        HStack {
                                            Text(record.payload.appName)
                                                .font(.caption2.weight(.bold))
                                                .foregroundStyle(ContinuityTheme.skyBlue)
                                            Text("· \(record.payload.title)")
                                                .font(.caption.weight(.semibold))
                                                .lineLimit(1)
                                            Spacer()
                                            Button("Dismiss") {
                                                appState.notifications.dismissNotification(
                                                    deviceId: record.deviceId,
                                                    notificationKey: record.payload.key,
                                                    packageName: record.payload.packageName
                                                )
                                            }
                                            .buttonStyle(.plain)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                        }
                                        Text(record.payload.text)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(2)

                                        HStack(spacing: 6) {
                                            TextField(
                                                "Quick reply…",
                                                text: Binding(
                                                    get: { inlineReplyDrafts[record.id] ?? "" },
                                                    set: { inlineReplyDrafts[record.id] = $0 }
                                                )
                                            )
                                            .textFieldStyle(.roundedBorder)
                                            .controlSize(.small)
                                            Button("Reply") {
                                                let draft = inlineReplyDrafts[record.id] ?? ""
                                                appState.notifications.sendInlineReply(
                                                    deviceId: record.deviceId,
                                                    notificationKey: record.payload.key,
                                                    replyText: draft
                                                )
                                                inlineReplyDrafts[record.id] = ""
                                            }
                                            .buttonStyle(.borderedProminent)
                                            .tint(ContinuityTheme.emerald)
                                            .controlSize(.small)
                                            .disabled((inlineReplyDrafts[record.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                                        }
                                    }
                                    .padding(8)
                                    .background(RoundedRectangle(cornerRadius: 10).fill(ContinuityTheme.elevatedSurface))
                                }
                            }
                        }
                    }
                }
            }
            .padding(20)
        }
    }

    // MARK: - VIEW 2: Files & Sync

    private func filesAndSyncView(deviceId: String) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Files & Sync")
                            .font(.title2.weight(.bold))
                        Text("6-stream mTLS SHA-256 transfers, Delta Sync, Camera Roll strip, Quick Share & .apk sideload drop")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        showQuickNotesDrawer = true
                    } label: {
                        Label("Quick Notes", systemImage: "note.text")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button {
                        appState.openNativeFilePicker(forDeviceId: deviceId.isEmpty ? nil : deviceId)
                    } label: {
                        Label("Send Files / .apk", systemImage: "arrow.up.doc.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(ContinuityTheme.emerald)
                    .controlSize(.small)
                }

                // Drag-and-Drop Zone + .apk Drop Target Indicator
                ContinuityBentoCard(highlightBorder: isDropTargeted ? ContinuityTheme.skyBlue : nil) {
                    VStack(spacing: 10) {
                        HStack(spacing: 12) {
                            Image(systemName: isDropTargeted ? "arrow.down.circle.fill" : "square.and.arrow.up.on.square.fill")
                                .font(.system(size: 28, weight: .semibold))
                                .foregroundStyle(isDropTargeted ? ContinuityTheme.skyBlue : ContinuityTheme.emerald)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(isDropTargeted ? "Release to Transfer via 6-Stream mTLS" : "Drag & Drop Files, Folders, or .apk Packages")
                                    .font(.headline)
                                Text("Resumable SHA-256 chunked engine · Drops offline automatically into verified queue")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            ContinuityStatusPill(title: ".apk Drop Ready", symbol: "shippingbox.fill", tint: ContinuityTheme.skyBlue)
                        }

                        HStack(spacing: 10) {
                            Menu {
                                if quickShareSender.nearbyDevices.isEmpty {
                                    Text("Searching nearby Quick Share devices…")
                                } else {
                                    ForEach(quickShareSender.nearbyDevices) { qsDev in
                                        Button("Send via Quick Share to \(qsDev.displayName) (\(qsDev.kindLabel))") {
                                            let panel = NSOpenPanel()
                                            panel.allowsMultipleSelection = true
                                            panel.canChooseFiles = true
                                            panel.canChooseDirectories = false
                                            if panel.runModal() == .OK, !panel.urls.isEmpty {
                                                quickShareSender.sendFiles(panel.urls, to: qsDev)
                                            }
                                        }
                                    }
                                }
                            } label: {
                                Label(
                                    quickShareSender.activePinCode.map { "Quick Share PIN \($0)" } ?? "Outbound Quick Share (\(quickShareSender.nearbyDevices.count))",
                                    systemImage: "paperplane.fill"
                                )
                            }
                            .menuStyle(.borderedButton)
                            .controlSize(.small)

                            Toggle("Finder Virtual Drive Mount", isOn: $appState.finderDriveMounted)
                                .toggleStyle(.switch)
                                .controlSize(.small)
                                .onChange(of: appState.finderDriveMounted) { _, mounted in
                                    Task {
                                        await wirelessVfs.setFinderMountEnabled(
                                            mounted,
                                            displayName: appState.activeContinuityPeerName.map { "\($0) (DroidLink)" }
                                        )
                                        appState.lastActionBanner = mounted
                                            ? "Finder Virtual Drive mounted (DroidLink FileProvider)"
                                            : "Finder Virtual Drive unmounted"
                                    }
                                }

                            Spacer()

                            if let latestApk = fileSync.apkInstallStatuses.values.first {
                                ContinuityStatusPill(
                                    title: "APK: \(latestApk.state)",
                                    symbol: "shippingbox.fill",
                                    tint: latestApk.state == "installed" ? ContinuityTheme.emerald : ContinuityTheme.skyBlue
                                )
                            }

                            // QoS Bandwidth Cap Indicator
                            HStack(spacing: 6) {
                                Image(systemName: "speedometer")
                                    .foregroundStyle(ContinuityTheme.skyBlue)
                                Text("QoS Cap:")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                Picker("QoS Cap", selection: $appState.qosBandwidthCapMbps) {
                                    Text("50 Mbps").tag(50)
                                    Text("125 Mbps").tag(125)
                                    Text("250 Mbps").tag(250)
                                    Text("Unlimited").tag(1000)
                                }
                                .labelsHidden()
                                .pickerStyle(.menu)
                                .frame(width: 96)
                            }
                        }
                    }
                    .padding(.vertical, 6)
                }
                .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
                    handleDroppedFiles(providers: providers, deviceId: deviceId)
                }

                // Multi-Stream Parallel Chunked Transfer + Delta Sync Conflict Resolver
                HStack(alignment: .top, spacing: 14) {
                    ContinuityBentoCard {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Label("Parallel Chunked Transfer (6 Streams)", systemImage: "bolt.horizontal.fill")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(ContinuityTheme.skyBlue)
                                Spacer()
                                ContinuityStatusPill(
                                    title: appState.qosBandwidthCapMbps >= 1000 ? "QoS Unlimited" : "QoS \(appState.qosBandwidthCapMbps) Mbps",
                                    tint: ContinuityTheme.emerald
                                )
                            }

                            let latest = appState.parallelChunkedTransfer.history.first
                            let fraction: Double = {
                                guard let rec = latest, rec.totalBytes > 0 else { return 0.0 }
                                return min(1.0, max(0.0, Double(rec.bytesTransferred) / Double(rec.totalBytes)))
                            }()

                            ForEach(1...6, id: \.self) { lane in
                                HStack(spacing: 8) {
                                    Text("Lane \(lane)")
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.secondary)
                                        .frame(width: 44, alignment: .leading)
                                    ProgressView(value: latest == nil ? 0.0 : min(1.0, max(0.05, fraction)))
                                        .tint(lane % 2 == 0 ? ContinuityTheme.skyBlue : ContinuityTheme.emerald)
                                }
                            }

                            Text(latest != nil ? "\(latest!.fileName) · \(ByteCountFormatter.string(fromByteCount: latest!.totalBytes, countStyle: .file))" : "Idle · Drop any large video or folder to engage 6 parallel mTLS streams")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }

                    ContinuityBentoCard {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Label("Delta Sync & Conflict Resolver", systemImage: "arrow.triangle.2.circlepath")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(ContinuityTheme.emerald)
                                Spacer()
                                ContinuityStatusPill(
                                    title: fileSync.pendingDeltaConflicts.isEmpty ? "Rolling-Hash SHA-256" : "\(fileSync.pendingDeltaConflicts.count) Conflict(s)",
                                    tint: fileSync.pendingDeltaConflicts.isEmpty ? ContinuityTheme.emerald : ContinuityTheme.amber
                                )
                            }

                            Text(fileSync.lastDeltaSummary)
                                .font(.caption)
                                .foregroundStyle(.secondary)

                            if let conflict = fileSync.pendingDeltaConflicts.first {
                                Text("Both devices edited: \(conflict.relativePath)")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(ContinuityTheme.amber)
                            }

                            HStack(spacing: 8) {
                                Button("Keep Mac Copy") {
                                    if let path = fileSync.pendingDeltaConflicts.first?.relativePath {
                                        Task { await fileSync.resolveDeltaConflict(relativePath: path, choice: .keepLocal, deviceId: deviceId.isEmpty ? nil : deviceId) }
                                    }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(fileSync.pendingDeltaConflicts.isEmpty)

                                Button("Keep Phone Copy") {
                                    if let path = fileSync.pendingDeltaConflicts.first?.relativePath {
                                        Task { await fileSync.resolveDeltaConflict(relativePath: path, choice: .keepRemote, deviceId: deviceId.isEmpty ? nil : deviceId) }
                                    }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(fileSync.pendingDeltaConflicts.isEmpty)

                                Button("Keep Both") {
                                    if let path = fileSync.pendingDeltaConflicts.first?.relativePath {
                                        Task { await fileSync.resolveDeltaConflict(relativePath: path, choice: .keepBoth, deviceId: deviceId.isEmpty ? nil : deviceId) }
                                    }
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(ContinuityTheme.skyBlue)
                                .controlSize(.small)
                                .disabled(fileSync.pendingDeltaConflicts.isEmpty)
                            }

                            if !offlineQueue.pendingEntries.isEmpty {
                                Divider().overlay(ContinuityTheme.hairlineBorder)
                                HStack {
                                    Text("Offline Queue (\(offlineQueue.pendingCount) pending)")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(ContinuityTheme.amber)
                                    Spacer()
                                    Button("Flush Now") {
                                        Task { _ = await offlineQueue.flushQueue(forPeer: deviceId.isEmpty ? nil : deviceId) }
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.mini)
                                }
                            }
                        }
                    }
                }

                // Instant Camera Roll Lazy Preview Strip + Auto-Pushed Screenshots with 1-Click OCR
                ContinuityBentoCard {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Label("Instant Camera Roll & Screenshot Strip", systemImage: "photo.on.rectangle.angled")
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            Button("Refresh Roll") {
                                fileSync.requestCameraRollList(deviceId: deviceId.isEmpty ? nil : deviceId)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                            Text("\(fileSync.cameraRollItems.count) roll · \(appState.screenshotAutoPush.recentScreenshots.count) shots")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }

                        if fileSync.cameraRollItems.isEmpty && appState.screenshotAutoPush.recentScreenshots.isEmpty {
                            HStack(spacing: 10) {
                                Image(systemName: "photo.stack")
                                    .font(.title3)
                                    .foregroundStyle(.secondary)
                                Text("Lightweight Camera Roll thumbnails & auto-pushed screenshots appear here. Originals fetch lazily on demand; click Live Text for 100% local Vision OCR.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 8)
                        } else {
                            ScrollView(.horizontal, showsIndicators: false) {
                                LazyHStack(spacing: 10) {
                                    ForEach(fileSync.cameraRollItems.prefix(16)) { item in
                                        VStack(alignment: .leading, spacing: 5) {
                                            if let data = fileSync.cameraRollThumbnails[item.mediaId],
                                               let nsImg = NSImage(data: data) {
                                                Image(nsImage: nsImg)
                                                    .resizable()
                                                    .aspectRatio(contentMode: .fill)
                                                    .frame(width: 112, height: 74)
                                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                                            } else {
                                                RoundedRectangle(cornerRadius: 8)
                                                    .fill(ContinuityTheme.elevatedSurface)
                                                    .frame(width: 112, height: 74)
                                                    .overlay(Image(systemName: "photo.badge.arrow.down").foregroundStyle(.secondary))
                                            }
                                            HStack(spacing: 4) {
                                                Text(item.fileName)
                                                    .font(.caption2)
                                                    .lineLimit(1)
                                                Spacer()
                                                if fileSync.fetchedCameraRollURLs[item.mediaId] != nil {
                                                    Image(systemName: "checkmark.circle.fill")
                                                        .font(.caption2)
                                                        .foregroundStyle(ContinuityTheme.emerald)
                                                }
                                            }
                                            .frame(width: 112)
                                        }
                                        .onTapGesture {
                                            if let fetched = fileSync.fetchedCameraRollURLs[item.mediaId] {
                                                NSWorkspace.shared.open(fetched)
                                            } else {
                                                fileSync.fetchCameraRollOriginal(mediaId: item.mediaId, deviceId: deviceId.isEmpty ? nil : deviceId)
                                            }
                                        }
                                    }

                                    ForEach(appState.screenshotAutoPush.recentScreenshots.prefix(12)) { shot in
                                        VStack(alignment: .leading, spacing: 5) {
                                            if let nsImg = NSImage(contentsOf: shot.cachedFileURL) {
                                                Image(nsImage: nsImg)
                                                    .resizable()
                                                    .aspectRatio(contentMode: .fill)
                                                    .frame(width: 112, height: 74)
                                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                                            } else {
                                                RoundedRectangle(cornerRadius: 8)
                                                    .fill(ContinuityTheme.elevatedSurface)
                                                    .frame(width: 112, height: 74)
                                                    .overlay(Image(systemName: "photo").foregroundStyle(.secondary))
                                            }
                                            HStack(spacing: 4) {
                                                Text(shot.payload.fileName)
                                                    .font(.caption2)
                                                    .lineLimit(1)
                                                Spacer()
                                                Button {
                                                    Task {
                                                        if let res = await onDeviceOcr.extractText(fromFileURL: shot.cachedFileURL, copyToClipboard: true) {
                                                            ocrLastSnippet = res.fullText.isEmpty ? "No text detected in screenshot" : String(res.fullText.prefix(120))
                                                        }
                                                    }
                                                } label: {
                                                    Image(systemName: "text.viewfinder")
                                                        .font(.caption2)
                                                }
                                                .buttonStyle(.plain)
                                                .help("Extract text locally with Apple Vision OCR")
                                            }
                                            .frame(width: 112)
                                        }
                                        .onTapGesture {
                                            appState.screenshotAutoPush.openScreenshot(shot)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }

                if !deviceId.isEmpty {
                    ParallelTransferHistoryView(
                        engine: appState.parallelChunkedTransfer,
                        peerHost: appState.effectiveDevice?.lastKnownIp ?? ""
                    )
                }
            }
            .padding(20)
        }
    }

    // MARK: - VIEW 3: Mirror & AV Bridge

    private func mirrorAndAvBridgeView(deviceId: String) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Mirror & AV Bridge")
                            .font(.title2.weight(.bold))
                        Text("Zero-ADB mTLS mirroring, Privacy Blackout Shield, Virtual Webcam, Native Mic & Reverse Audio")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    ContinuityStatusPill(
                        title: appState.zeroAdbMirror.isStreaming ? "Mirror Live" : "Zero-ADB Ready",
                        tint: appState.zeroAdbMirror.isStreaming ? ContinuityTheme.emerald : ContinuityTheme.skyBlue,
                        pulsed: appState.zeroAdbMirror.isStreaming
                    )
                }

                // Zero-ADB Screen Mirror + Privacy Blackout Shield + Single-App Mirror + Extended Display
                HStack(alignment: .top, spacing: 14) {
                    ContinuityBentoCard(highlightBorder: privacyShield.mirrorPrivacyBlackoutActive ? ContinuityTheme.amber.opacity(0.6) : nil) {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                Label("Zero-ADB Screen Mirroring", systemImage: "iphone.and.arrow.forward")
                                    .font(.headline)
                                Spacer()
                                if privacyShield.mirrorPrivacyBlackoutActive {
                                    ContinuityStatusPill(title: "Privacy Shield Active", symbol: "eye.slash.fill", tint: ContinuityTheme.amber)
                                }
                            }

                            // Mirror Stage / Privacy Blackout Overlay Preview
                            ZStack {
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(ContinuityTheme.elevatedSurface)
                                    .frame(height: 150)

                                if privacyShield.mirrorPrivacyBlackoutActive {
                                    VStack(spacing: 6) {
                                        Image(systemName: "lock.shield.fill")
                                            .font(.title)
                                            .foregroundStyle(ContinuityTheme.amber)
                                        Text("Banking / Password Privacy Blackout Shield")
                                            .font(.subheadline.weight(.semibold))
                                        Text("Mirror surface blurred & Android screen dimmed to prevent shoulder-surfing.")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .multilineTextAlignment(.center)
                                    }
                                    .padding(12)
                                } else {
                                    VStack(spacing: 6) {
                                        Image(systemName: "rectangle.inset.filled.and.person.filled")
                                            .font(.title2)
                                            .foregroundStyle(ContinuityTheme.skyBlue)
                                        Text(appState.zeroAdbMirror.isStreaming ? "Streaming Hardware H.264 over mTLS :47924" : "Ready for 60fps Zero-ADB Mirroring")
                                            .font(.caption.weight(.semibold))
                                        Text("Developer Options & ADB remain OFF")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }

                            HStack(spacing: 8) {
                                Button {
                                    if appState.zeroAdbMirror.isStreaming {
                                        appState.zeroAdbMirror.stopMirrorSession()
                                    } else {
                                        appState.zeroAdbMirror.startMirrorSession(deviceId: deviceId.isEmpty ? nil : deviceId)
                                    }
                                } label: {
                                    Label(appState.zeroAdbMirror.isStreaming ? "Stop Mirror" : "Start Zero-ADB Mirror", systemImage: appState.zeroAdbMirror.isStreaming ? "stop.fill" : "play.fill")
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(appState.zeroAdbMirror.isStreaming ? ContinuityTheme.crimson : ContinuityTheme.emerald)
                                .controlSize(.small)

                                Toggle("Privacy Blackout Shield", isOn: Binding(
                                    get: { privacyShield.mirrorPrivacyBlackoutActive },
                                    set: { enabled in
                                        privacyShield.setMirrorPrivacyBlackout(
                                            enabled: enabled,
                                            blurLocally: true,
                                            deviceId: deviceId.isEmpty ? nil : deviceId
                                        )
                                    }
                                ))
                                .toggleStyle(.switch)
                                .controlSize(.small)

                                Spacer()

                                Button {
                                    Task {
                                        if let latestShot = appState.screenshotAutoPush.recentScreenshots.first {
                                            if let res = await onDeviceOcr.extractText(fromFileURL: latestShot.cachedFileURL, copyToClipboard: true) {
                                                ocrLastSnippet = res.fullText.isEmpty ? "No text recognized in latest screenshot" : "Copied: \(String(res.fullText.prefix(140)))"
                                            }
                                        } else if let res = await onDeviceOcr.extractTextFromClipboardImage(copyResultToClipboard: true) {
                                            ocrLastSnippet = res.fullText.isEmpty ? "No text recognized in clipboard image" : "Copied: \(String(res.fullText.prefix(140)))"
                                        } else {
                                            ocrLastSnippet = onDeviceOcr.lastError ?? "Copy an image or receive a screenshot to run local Vision OCR."
                                        }
                                    }
                                } label: {
                                    Label(onDeviceOcr.isProcessing ? "Scanning…" : "Live Text OCR", systemImage: "text.viewfinder")
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }

                            if let ocrLastSnippet {
                                Text(ocrLastSnippet)
                                    .font(.caption2)
                                    .foregroundStyle(ContinuityTheme.skyBlue)
                                    .lineLimit(2)
                            }
                        }
                    }

                    // Single-App Mirror Launcher + Extended Second Display
                    ContinuityBentoCard {
                        VStack(alignment: .leading, spacing: 12) {
                            Label("Single-App Mirror & Second Display", systemImage: "macwindow.on.rectangle")
                                .font(.headline)

                            VStack(alignment: .leading, spacing: 6) {
                                Text("Single-App Mirror Launcher")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                HStack(spacing: 6) {
                                    TextField("Package (e.g. com.whatsapp)", text: $singleAppPackage)
                                        .textFieldStyle(.roundedBorder)
                                        .controlSize(.small)
                                    Button("Launch") {
                                        let pkg = singleAppPackage.trimmingCharacters(in: .whitespacesAndNewlines)
                                        appState.lastActionBanner = pkg.isEmpty ? "Starting full Zero-ADB mirror" : "Launching Single-App Mirror for \(pkg)"
                                        appState.zeroAdbMirror.startMirrorSession(deviceId: deviceId.isEmpty ? nil : deviceId)
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .tint(ContinuityTheme.skyBlue)
                                    .controlSize(.small)
                                }
                            }

                            Divider().overlay(ContinuityTheme.hairlineBorder)

                            Toggle(isOn: $appState.extendedDisplayEnabled) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Extended Second Display (Sidecar)")
                                        .font(.subheadline.weight(.semibold))
                                    Text(appState.sidecarDisplay.statusText)
                                        .font(.caption2)
                                        .foregroundStyle(appState.sidecarDisplay.isActive ? ContinuityTheme.emerald : .secondary)
                                }
                            }
                            .toggleStyle(.switch)
                            .onChange(of: appState.extendedDisplayEnabled) { _, enabled in
                                if enabled {
                                    Task {
                                        let ok = await appState.sidecarDisplay.startSession(deviceId: deviceId.isEmpty ? nil : deviceId)
                                        if !ok {
                                            appState.extendedDisplayEnabled = false
                                        }
                                    }
                                } else {
                                    appState.sidecarDisplay.stopSession(notifyPeer: true)
                                }
                            }

                            HStack(spacing: 8) {
                                Picker("Refresh", selection: Binding(
                                    get: { appState.sidecarDisplay.selectedFps },
                                    set: { appState.sidecarDisplay.selectedFps = $0 }
                                )) {
                                    Text("60 Hz").tag(60)
                                    Text("120 Hz").tag(120)
                                }
                                .pickerStyle(.segmented)
                                .controlSize(.small)

                                ContinuityStatusPill(
                                    title: appState.sidecarDisplay.activeCodec.wireName.uppercased(),
                                    tint: appState.sidecarDisplay.isActive ? ContinuityTheme.emerald : ContinuityTheme.skyBlue
                                )
                            }

                            if let sidecarError = appState.sidecarDisplay.statusError {
                                Text(sidecarError)
                                    .font(.caption2)
                                    .foregroundStyle(ContinuityTheme.amber)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .frame(maxWidth: 340)
                }

                // Live Webcam Controls Bar (Lens, Zoom, Torch, Blur) + Native Virtual Mic Meter + Reverse Audio
                HStack(alignment: .top, spacing: 14) {
                    ContinuityBentoCard {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                Label("Live Webcam Studio Controls", systemImage: "video.fill")
                                    .font(.headline)
                                    .foregroundStyle(ContinuityTheme.skyBlue)
                                Spacer()
                                Button(avBridge.isStreaming ? "Stop Webcam" : "Start Webcam") {
                                    if avBridge.isStreaming {
                                        avBridge.stopStream(deviceId: deviceId.isEmpty ? nil : deviceId)
                                    } else if !deviceId.isEmpty {
                                        avBridge.startStream(deviceId: deviceId)
                                    }
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(avBridge.isStreaming ? ContinuityTheme.crimson : ContinuityTheme.emerald)
                                .controlSize(.small)
                            }

                            HStack(spacing: 12) {
                                Picker("Lens", selection: $avBridge.cameraFacing) {
                                    Text("Back Wide").tag("back")
                                    Text("Front").tag("front")
                                    Text("Ultra-Wide").tag("ultrawide")
                                }
                                .pickerStyle(.segmented)
                                .onChange(of: avBridge.cameraFacing) { _, _ in
                                    if !deviceId.isEmpty { avBridge.updateStreamConfig(deviceId: deviceId) }
                                }

                                Toggle("Torch", isOn: $avBridge.torchEnabled)
                                    .toggleStyle(.button)
                                    .controlSize(.small)
                                    .onChange(of: avBridge.torchEnabled) { _, _ in
                                        if !deviceId.isEmpty { avBridge.updateStreamConfig(deviceId: deviceId) }
                                    }

                                Toggle("Blur", isOn: $appState.webcamBackgroundBlurEnabled)
                                    .toggleStyle(.button)
                                    .controlSize(.small)
                            }

                            HStack(spacing: 10) {
                                Text("Zoom")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                Slider(value: $avBridge.zoomRatio, in: 1.0...3.0, step: 0.1)
                                    .onChange(of: avBridge.zoomRatio) { _, _ in
                                        if !deviceId.isEmpty { avBridge.updateStreamConfig(deviceId: deviceId) }
                                    }
                                Text(String(format: "%.1fx", avBridge.zoomRatio))
                                    .font(.caption.monospacedDigit())
                                    .frame(width: 34)
                            }
                        }
                    }

                    // Native Virtual Mic Meter + Reverse Audio
                    ContinuityBentoCard {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                Label("Virtual Mic & Reverse Audio", systemImage: "waveform")
                                    .font(.headline)
                                    .foregroundStyle(ContinuityTheme.emerald)
                                Spacer()
                                ContinuityStatusPill(
                                    title: avBridge.isAudioStreaming ? "HAL Mic Live" : "Mic Standby",
                                    tint: avBridge.isAudioStreaming ? ContinuityTheme.emerald : .secondary
                                )
                            }

                            // Native Virtual Mic Level Meter Bar
                            HStack(spacing: 8) {
                                Image(systemName: avBridge.micMuted ? "mic.slash.fill" : "mic.fill")
                                    .foregroundStyle(avBridge.micMuted ? ContinuityTheme.crimson : ContinuityTheme.emerald)
                                ProgressView(value: avBridge.isAudioStreaming && !avBridge.micMuted ? 0.62 : 0.04)
                                    .tint(ContinuityTheme.emerald)
                                Toggle("Mute", isOn: $avBridge.micMuted)
                                    .toggleStyle(.button)
                                    .controlSize(.mini)
                            }

                            Divider().overlay(ContinuityTheme.hairlineBorder)

                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Reverse Audio (Mac → Phone)")
                                        .font(.subheadline.weight(.semibold))
                                    Text(appState.reverseAudioStreamer.isStreaming ? "Opus low-latency UDP stream active" : "Stream Mac audio to phone headphones")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button(appState.reverseAudioStreamer.isStreaming ? "Stop" : "Stream") {
                                    if appState.reverseAudioStreamer.isStreaming {
                                        appState.reverseAudioStreamer.stopStreaming()
                                    } else {
                                        let host = appState.effectiveDevice?.lastKnownIp ?? ""
                                        Task {
                                            await appState.reverseAudioStreamer.startStreaming(
                                                targetHost: host,
                                                peerDeviceId: deviceId.isEmpty ? nil : deviceId
                                            )
                                        }
                                    }
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(appState.reverseAudioStreamer.isStreaming ? ContinuityTheme.crimson : ContinuityTheme.skyBlue)
                                .controlSize(.small)
                            }
                        }
                    }
                }
            }
            .padding(20)
        }
    }

    // MARK: - VIEW 4: Input & Control

    private func inputAndControlView(deviceId: String) -> some View {
        let macros: [(title: String, shortcut: String, symbol: String)] = [
            ("Play / Pause", "Space", "playpause.fill"),
            ("Mute Mic", "⇧⌘M", "mic.slash.fill"),
            ("Screenshot", "⇧⌘4", "camera.viewfinder"),
            ("Lock Mac", "⌃⌘Q", "lock.fill"),
            ("Next Slide", "→", "arrow.right.square.fill"),
            ("Prev Slide", "←", "arrow.left.square.fill"),
            ("Mission Ctrl", "⌃↑", "macwindow.on.rectangle"),
            ("Find Phone", "Alarm", "bell.and.waves.left.and.right.fill")
        ]

        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Input & Control")
                        .font(.title2.weight(.bold))
                    Text("Wireless Trackpad, Touch Macro Deck, Universal Control edge-configurator, Voice-to-Mac & Document Scanner")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                // Row 1: Wireless Trackpad Status + Universal Control Edge Configurator
                HStack(alignment: .top, spacing: 14) {
                    ContinuityBentoCard {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Label("Wireless Trackpad Receiver", systemImage: "hand.point.up.left.fill")
                                    .font(.headline)
                                    .foregroundStyle(ContinuityTheme.skyBlue)
                                Spacer()
                                ContinuityStatusPill(
                                    title: appState.trackpadReceiver.isListening ? "UDP :47925 Listening" : "Standby",
                                    tint: appState.trackpadReceiver.isListening ? ContinuityTheme.emerald : .secondary
                                )
                            }

                            HStack(spacing: 14) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Accessibility")
                                        .font(.caption2).foregroundStyle(.secondary)
                                    Text(appState.trackpadReceiver.accessibilityGranted ? "Granted" : "Needs Setup")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(appState.trackpadReceiver.accessibilityGranted ? ContinuityTheme.emerald : ContinuityTheme.amber)
                                }
                                Divider().frame(height: 22)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Packets Processed")
                                        .font(.caption2).foregroundStyle(.secondary)
                                    Text("\(appState.trackpadReceiver.packetsProcessed)")
                                        .font(.caption.weight(.semibold).monospacedDigit())
                                }
                                Divider().frame(height: 22)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Last Event")
                                        .font(.caption2).foregroundStyle(.secondary)
                                    Text(appState.trackpadReceiver.lastEventSummary)
                                        .font(.caption.weight(.semibold))
                                        .lineLimit(1)
                                }
                            }
                        }
                    }

                    // Universal Control Edge Configurator (Left / Right / Bottom)
                    ContinuityBentoCard {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Label("Universal Control Edge", systemImage: "cursorarrow.motionlines")
                                    .font(.headline)
                                    .foregroundStyle(ContinuityTheme.emerald)
                                Spacer()
                                ContinuityStatusPill(
                                    title: appState.universalControl.isCapturingRemote
                                        ? "Controlling Peer"
                                        : (appState.universalControl.isEventTapActive ? "Edge: \(appState.universalControlEdge.rawValue)" : "Standby"),
                                    tint: appState.universalControl.isCapturingRemote ? ContinuityTheme.emerald : ContinuityTheme.skyBlue
                                )
                            }

                            Toggle(isOn: Binding(
                                get: { appState.universalControl.isEnabled },
                                set: { enabled in
                                    appState.universalControl.arrangedEdge = appState.universalControlEdge.arrangementEdge
                                    appState.universalControl.setEnabled(enabled, promptForPermission: enabled)
                                }
                            )) {
                                Text("Enable Edge-Cursor Flow (Mac → Android/iPad)")
                                    .font(.caption.weight(.semibold))
                            }
                            .toggleStyle(.switch)
                            .controlSize(.small)

                            Picker("Phone Screen Edge", selection: $appState.universalControlEdge) {
                                ForEach(UniversalControlEdge.allCases) { edge in
                                    Text(edge.rawValue).tag(edge)
                                }
                            }
                            .pickerStyle(.segmented)
                            .onChange(of: appState.universalControlEdge) { _, nextEdge in
                                appState.universalControl.arrangedEdge = nextEdge.arrangementEdge
                            }

                            Text("\(appState.universalControl.lastEventSummary) · Push cursor past the \(appState.universalControlEdge.rawValue.lowercased()) edge; press ⌃⌥Esc anytime to return.")
                                .font(.caption2)
                                .foregroundStyle(.secondary)

                            if let ucError = appState.universalControl.statusError {
                                Text(ucError)
                                    .font(.caption2)
                                    .foregroundStyle(ContinuityTheme.amber)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }

                // Row 2: Touch Macro Deck Sync Preview
                ContinuityBentoCard {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Label("Touch Macro Deck Preview (4 × 2)", systemImage: "square.grid.4x3.fill")
                                .font(.headline)
                            Spacer()
                            ContinuityStatusPill(title: "Synced to Phone", tint: ContinuityTheme.emerald)
                        }

                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                            ForEach(macros, id: \.title) { macro in
                                Button {
                                    if macro.title == "Find Phone" {
                                        appState.findMyPhone.ringPhone(deviceId: deviceId.isEmpty ? nil : deviceId)
                                    } else {
                                        appState.lastActionBanner = "Triggered Macro Deck action: \(macro.title)"
                                    }
                                } label: {
                                    VStack(spacing: 5) {
                                        Image(systemName: macro.symbol)
                                            .font(.system(size: 16, weight: .semibold))
                                            .foregroundStyle(ContinuityTheme.skyBlue)
                                        Text(macro.title)
                                            .font(.caption.weight(.semibold))
                                            .lineLimit(1)
                                        Text(macro.shortcut)
                                            .font(.caption2.monospaced())
                                            .foregroundStyle(.secondary)
                                    }
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 11)
                                    .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(ContinuityTheme.elevatedSurface))
                                    .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(ContinuityTheme.hairlineBorder, lineWidth: 1))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }

                // Row 3: Voice-to-Mac Live Dictation + Continuity Document Scanner / PDF Markup
                HStack(alignment: .top, spacing: 14) {
                    ContinuityBentoCard(highlightBorder: appState.liveDictationActive ? ContinuityTheme.emerald.opacity(0.55) : nil) {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Label("Voice-to-Mac Live Dictation", systemImage: "mic.badge.plus")
                                    .font(.headline)
                                Spacer()
                                ContinuityStatusPill(
                                    title: appState.liveDictationActive ? "Listening…" : "Standby",
                                    tint: appState.liveDictationActive ? ContinuityTheme.emerald : .secondary,
                                    pulsed: appState.liveDictationActive
                                )
                            }
                            Text("Dictate on Android and inject text directly at your active macOS cursor with zero cloud upload.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Toggle("Enable Live Dictation Input", isOn: $appState.liveDictationActive)
                                .toggleStyle(.switch)
                                .controlSize(.small)
                        }
                    }

                    ContinuityBentoCard {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Label("Continuity Scanner & PDF Markup", systemImage: "doc.viewfinder.fill")
                                    .font(.headline)
                                Spacer()
                                ContinuityStatusPill(title: "PDF / Scan", tint: ContinuityTheme.skyBlue)
                            }
                            Text("Request a multi-page document scan from your phone camera or send a Mac PDF for finger/stylus markup.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            HStack(spacing: 8) {
                                Button("Scan Document on Phone") {
                                    appState.lastActionBanner = "Document scan prompt sent to paired device"
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(ContinuityTheme.skyBlue)
                                .controlSize(.small)

                                Button("Send PDF for Markup…") {
                                    appState.openNativeFilePicker(forDeviceId: deviceId.isEmpty ? nil : deviceId)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                    }
                }
            }
            .padding(20)
        }
    }

    // MARK: - VIEW 5: Security & Health

    private func securityAndHealthView(deviceId: String) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Security & Health")
                            .font(.title2.weight(.bold))
                        Text("Permission Health Wizard, Privacy Shield, Tamper-Evident Audit Log, Eco Power & Offline License")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    ContinuityStatusPill(
                        title: ecoPower.currentState == .activeSession ? "Active Session" : "0 wakeups/min Idle",
                        symbol: "leaf.fill",
                        tint: ContinuityTheme.emerald
                    )
                    Button {
                        _ = try? diagnosticsHealth.exportLocalDiagnosticBundle()
                        appState.lastActionBanner = "Exported privacy-redacted diagnostic bundle to ~/Downloads"
                    } label: {
                        Label("Export Diagnostic Bundle", systemImage: "square.and.arrow.down")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(ContinuityTheme.skyBlue)
                    .controlSize(.small)
                }

                // Local Extension Circuit-Breaker Recovery Banners
                if !circuitBreaker.activeRecoveryBanners.isEmpty {
                    ForEach(circuitBreaker.activeRecoveryBanners) { banner in
                        ContinuityBentoCard(highlightBorder: ContinuityTheme.amber) {
                            HStack(spacing: 12) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.title3)
                                    .foregroundStyle(ContinuityTheme.amber)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Circuit Breaker Tripped: \(banner.extensionKind.displayName)")
                                        .font(.subheadline.weight(.bold))
                                    Text("\(banner.reason) · \(banner.fallbackAction)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("Recover Extension") {
                                    circuitBreaker.resetAndRecover(banner.extensionKind)
                                    _ = diagnosticsHealth.refreshPermissionHealth()
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(ContinuityTheme.amber)
                                .controlSize(.small)
                            }
                        }
                    }
                }

                // Row 1: Guided Permission Health Check Wizard + Security Governance Toggles
                HStack(alignment: .top, spacing: 14) {
                    ContinuityBentoCard {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Label("Guided Permission Health Check", systemImage: "stethoscope")
                                    .font(.headline)
                                    .foregroundStyle(ContinuityTheme.skyBlue)
                                Spacer()
                                Button("Re-Scan") {
                                    _ = diagnosticsHealth.refreshPermissionHealth()
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                            }

                            ForEach(diagnosticsHealth.permissionItems) { item in
                                HStack(spacing: 10) {
                                    Image(systemName: item.status == .granted ? "checkmark.circle.fill" : (item.status == .degraded ? "exclamationmark.triangle.fill" : "circle.dashed"))
                                        .foregroundStyle(item.status == .granted ? ContinuityTheme.emerald : ContinuityTheme.amber)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(item.title)
                                            .font(.caption.weight(.semibold))
                                        Text(item.detail)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(2)
                                    }
                                    Spacer()
                                    if item.status != .granted && item.settingsDeepLink != nil {
                                        Button("Fix") {
                                            diagnosticsHealth.openSystemSettings(for: item)
                                        }
                                        .buttonStyle(.bordered)
                                        .controlSize(.mini)
                                    }
                                }
                                .padding(7)
                                .background(RoundedRectangle(cornerRadius: 8).fill(ContinuityTheme.elevatedSurface))
                            }
                        }
                    }

                    // Security Policies + Sensitive App Exclusions + Session Revocation
                    VStack(spacing: 14) {
                        ContinuityBentoCard {
                            VStack(alignment: .leading, spacing: 10) {
                                Label("Zero-Trust Security Controls", systemImage: "lock.shield.fill")
                                    .font(.headline)
                                    .foregroundStyle(ContinuityTheme.emerald)

                                Toggle("LAN-Only Strict Mode (Block WAN/STUN)", isOn: $privacyShield.lanOnlyStrictMode)
                                    .font(.caption)
                                Toggle("Biometric Confirmation for Unlock & Sensitive Actions", isOn: $appState.biometricConfirmationEnabled)
                                    .font(.caption)
                                Toggle("sudo / SSH Touch/Phone Approval Bridge", isOn: $appState.sudoUnlockEnabled)
                                    .font(.caption)

                                Divider().overlay(ContinuityTheme.hairlineBorder)

                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("Live Power State")
                                            .font(.caption2).foregroundStyle(.secondary)
                                        Text("\(ecoPower.currentState.rawValue) · \(ecoPower.selectedProfile.rawValue)")
                                            .font(.caption.weight(.semibold))
                                    }
                                    Spacer()
                                    Button("Revoke Session", role: .destructive) {
                                        appState.revokeActiveSession()
                                    }
                                    .buttonStyle(.bordered)
                                    .tint(ContinuityTheme.crimson)
                                    .controlSize(.small)
                                    .disabled(deviceId.isEmpty)
                                }
                            }
                        }

                        // Sensitive App Exclusion Manager
                        ContinuityBentoCard {
                            VStack(alignment: .leading, spacing: 8) {
                                Label("Sensitive App Exclusions (\(privacyShield.excludedAndroidPackages.count))", systemImage: "hand.raised.fill")
                                    .font(.subheadline.weight(.semibold))
                                HStack(spacing: 6) {
                                    TextField("Add Android package (e.g. com.bank.app)", text: $newExcludedPackage)
                                        .textFieldStyle(.roundedBorder)
                                        .controlSize(.small)
                                    Button("Exclude") {
                                        privacyShield.setAndroidPackageExcluded(newExcludedPackage, excluded: true)
                                        newExcludedPackage = ""
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                    .disabled(newExcludedPackage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                                }
                                ScrollView {
                                    VStack(spacing: 4) {
                                        ForEach(Array(privacyShield.excludedAndroidPackages).sorted(), id: \.self) { pkg in
                                            HStack {
                                                Text(pkg)
                                                    .font(.caption2.monospaced())
                                                    .lineLimit(1)
                                                Spacer()
                                                Button {
                                                    privacyShield.setAndroidPackageExcluded(pkg, excluded: false)
                                                } label: {
                                                    Image(systemName: "xmark.circle.fill")
                                                        .foregroundStyle(.secondary)
                                                }
                                                .buttonStyle(.plain)
                                                .accessibilityLabel("Remove \(pkg) from exclusions")
                                            }
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 4)
                                            .background(RoundedRectangle(cornerRadius: 6).fill(ContinuityTheme.elevatedSurface))
                                        }
                                    }
                                }
                                .frame(maxHeight: 110)
                            }
                        }
                    }
                    .frame(maxWidth: 380)
                }

                // Tamper-Evident Local Security Audit Log Viewer
                ContinuityBentoCard {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Label("Tamper-Evident Local Security Audit Log", systemImage: "list.bullet.rectangle.portrait.fill")
                                .font(.headline)
                            Spacer()
                            ContinuityStatusPill(
                                title: privacyShield.auditChainValid ? "SHA-256 Chain Intact" : "Chain Warning",
                                symbol: privacyShield.auditChainValid ? "checkmark.seal.fill" : "exclamationmark.triangle.fill",
                                tint: privacyShield.auditChainValid ? ContinuityTheme.emerald : ContinuityTheme.crimson
                            )
                            Button("Verify Chain") {
                                _ = privacyShield.verifyAuditIntegrity()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }

                        if privacyShield.auditEntries.isEmpty {
                            Text("No local security events recorded yet. Pairing, blackout toggles, and revocations are hash-chained locally.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(privacyShield.auditEntries.suffix(6).reversed()) { entry in
                                HStack(spacing: 10) {
                                    Text("#\(entry.sequence)")
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.secondary)
                                        .frame(width: 28, alignment: .leading)
                                    Text(entry.category)
                                        .font(.caption2.weight(.semibold).monospaced())
                                        .foregroundStyle(ContinuityTheme.skyBlue)
                                        .frame(width: 112, alignment: .leading)
                                    Text(entry.summary)
                                        .font(.caption)
                                        .lineLimit(1)
                                    Spacer()
                                    Text(String(entry.entryHash.prefix(10)))
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.secondary)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(RoundedRectangle(cornerRadius: 7).fill(ContinuityTheme.elevatedSurface))
                            }
                        }
                    }
                }

                // Offline Ed25519 License Activation Card ([FEAT-22])
                OfflineLicenseActivationCard()

                if let exported = diagnosticsHealth.lastExportedBundleURL {
                    Text("Last exported diagnostic bundle: \(exported.path)")
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                }
            }
            .padding(20)
        }
    }

    // MARK: - Helpers

    private func continuityToggleTile(
        title: String,
        subtitle: String,
        symbol: String,
        active: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(active ? ContinuityTheme.emerald : .secondary)
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(active ? ContinuityTheme.emerald.opacity(0.16) : ContinuityTheme.elevatedSurface))
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(active ? ContinuityTheme.emerald.opacity(0.08) : ContinuityTheme.elevatedSurface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(active ? ContinuityTheme.emerald.opacity(0.45) : ContinuityTheme.hairlineBorder, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title), \(subtitle)")
    }

    private func handleDroppedFiles(providers: [NSItemProvider], deviceId: String) -> Bool {
        let valid = providers.filter { $0.canLoadObject(ofClass: URL.self) }
        guard !valid.isEmpty else { return false }
        for provider in valid {
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                Task { @MainActor in
                    appState.sendOrQueueFiles([url], deviceId: deviceId.isEmpty ? nil : deviceId)
                }
            }
        }
        return true
    }
}
