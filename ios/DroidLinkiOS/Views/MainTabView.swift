// Built with DroidLink by Vaibhav Tripathi.

import DroidLinkCore
import SwiftUI

public enum DroidLinkIOSTab: String, CaseIterable, Identifiable {
    case dashboard = "Overview"
    case files = "Files"
    case trackpad = "Control"
    case camera = "Mirror & AV"
    case workspace = "Security"

    public var id: String { rawValue }

    public var systemImage: String {
        switch self {
        case .dashboard: return "macbook.and.iphone"
        case .files: return "arrow.up.arrow.down.circle.fill"
        case .trackpad: return "hand.point.up.left.fill"
        case .camera: return "video.fill"
        case .workspace: return "checkmark.shield.fill"
        }
    }
}

/// Adaptive iPhone (TabView) & iPad (NavigationSplitView) shell for DroidLink iOS Companion v3.1.0.
public struct MainTabView: View {
    @EnvironmentObject private var manager: IOSConnectionManager
    @ObservedObject private var themeSettings = DroidLinkThemeSettings.shared
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var selectedTab: DroidLinkIOSTab = .dashboard
    @State private var showingPairingSheet = false

    public init() {}

    public var body: some View {
        Group {
            if horizontalSizeClass == .regular {
                NavigationSplitView {
                    List(DroidLinkIOSTab.allCases, selection: Binding<DroidLinkIOSTab?>(
                        get: { selectedTab },
                        set: { if let v = $0 { selectedTab = v } }
                    )) { tab in
                        HStack {
                            Label(tab.rawValue, systemImage: tab.systemImage)
                            Spacer()
                            if tab == .files && manager.pendingOfflineQueueCount > 0 {
                                StatusPillView(
                                    text: "\(manager.pendingOfflineQueueCount)",
                                    color: DroidLinkTheme.amber
                                )
                            }
                        }
                        .tag(tab)
                    }
                    .navigationTitle("DroidLink")
                } detail: {
                    tabContent(selectedTab)
                }
            } else {
                TabView(selection: $selectedTab) {
                    ForEach(DroidLinkIOSTab.allCases) { tab in
                        NavigationStack {
                            tabContent(tab)
                        }
                        .tabItem {
                            Label(tab.rawValue, systemImage: tab.systemImage)
                        }
                        .badge(tab == .files ? manager.pendingOfflineQueueCount : 0)
                        .tag(tab)
                    }
                }
            }
        }
        .preferredColorScheme(themeSettings.preferredColorScheme)
        .tint(DroidLinkTheme.skyBlue)
        .sheet(isPresented: $showingPairingSheet) {
            NavigationStack {
                PairingView()
                    .environmentObject(manager)
            }
            .preferredColorScheme(themeSettings.preferredColorScheme)
        }
    }

    @ViewBuilder
    private func tabContent(_ tab: DroidLinkIOSTab) -> some View {
        switch tab {
        case .dashboard:
            DashboardView(
                onOpenPairing: { showingPairingSheet = true },
                onSelectTab: { target in selectedTab = target }
            )
        case .files:
            FileTransferView()
        case .trackpad:
            TrackpadView()
        case .camera:
            CameraStreamView()
        case .workspace:
            WorkspaceHubView(onOpenPairing: { showingPairingSheet = true })
        }
    }
}

private struct WorkspaceHubView: View {
    @EnvironmentObject private var manager: IOSConnectionManager
    @ObservedObject private var themeSettings = DroidLinkThemeSettings.shared
    let onOpenPairing: () -> Void

    var body: some View {
        List {
            Section("Continuity & Productivity") {
                NavigationLink {
                    ClipboardView()
                } label: {
                    Label("Universal Clipboard & 60s OTP Shield", systemImage: "doc.on.clipboard.fill")
                }
                NavigationLink {
                    QuickNotesView()
                } label: {
                    Label("Shared Quick Notes", systemImage: "note.text")
                }
                NavigationLink {
                    BackupAndSettingsView(onOpenPairing: onOpenPairing)
                } label: {
                    Label("Security, Eco Power & Photo Backup", systemImage: "checkmark.shield.fill")
                }
            }

            Section("Quick Health Snapshot") {
                LabeledContent("Theme") {
                    Text(themeSettings.mode.displayName)
                        .foregroundStyle(DroidLinkTheme.skyBlue)
                }
                LabeledContent("Smart Eco Power") {
                    Text("\(manager.ecoPowerProfile.rawValue) • \(manager.ecoPowerState.rawValue)")
                        .font(.caption.monospaced())
                        .foregroundStyle(DroidLinkTheme.emerald)
                }
                LabeledContent("Offline Queue") {
                    Text(manager.pendingOfflineQueueCount == 0 ? "All Delivered" : "\(manager.pendingOfflineQueueCount) Pending")
                        .foregroundStyle(manager.pendingOfflineQueueCount == 0 ? DroidLinkTheme.emerald : DroidLinkTheme.amber)
                }
            }

            Section("Multi-Mac Pairing") {
                Button {
                    onOpenPairing()
                } label: {
                    Label("Pair New Mac (QR or PIN)", systemImage: "qrcode.viewfinder")
                }
            }

            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text("DroidLink iOS Companion v3.1.0")
                        .font(.footnote.weight(.semibold))
                    Text("Wire Protocol v\(DroidLinkAppMetadata.protocolVersion) • Built with DroidLink by Vaibhav Tripathi")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            }
        }
        .scrollContentBackground(.hidden)
        .background(DroidLinkTheme.canvas.ignoresSafeArea())
        .navigationTitle("Security & More")
    }
}
