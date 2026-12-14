// Built with DroidLink by Vaibhav Tripathi.

import DroidLinkCore
import SwiftUI

public enum DroidLinkIOSTab: String, CaseIterable, Identifiable {
    case dashboard = "Dashboard"
    case files = "Files"
    case trackpad = "Trackpad"
    case camera = "Webcam"
    case workspace = "More"

    public var id: String { rawValue }

    public var systemImage: String {
        switch self {
        case .dashboard: return "macbook.and.iphone"
        case .files: return "arrow.up.arrow.down.circle.fill"
        case .trackpad: return "hand.point.up.left.fill"
        case .camera: return "video.fill"
        case .workspace: return "square.grid.2x2.fill"
        }
    }
}

/// Adaptive iPhone (TabView) & iPad (NavigationSplitView) shell for DroidLink iOS Companion v2.5.0.
public struct MainTabView: View {
    @EnvironmentObject private var manager: IOSConnectionManager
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
                        Label(tab.rawValue, systemImage: tab.systemImage)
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
                        .tag(tab)
                    }
                }
            }
        }
        .sheet(isPresented: $showingPairingSheet) {
            NavigationStack {
                PairingView()
                    .environmentObject(manager)
            }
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
    let onOpenPairing: () -> Void

    var body: some View {
        List {
            Section("Productivity & Continuity") {
                NavigationLink {
                    ClipboardView()
                } label: {
                    Label("Universal Clipboard & Snippets", systemImage: "doc.on.clipboard.fill")
                }
                NavigationLink {
                    QuickNotesView()
                } label: {
                    Label("Shared Quick Notes", systemImage: "note.text")
                }
                NavigationLink {
                    BackupAndSettingsView(onOpenPairing: onOpenPairing)
                } label: {
                    Label("Photo Backup & Settings", systemImage: "photo.on.rectangle.angled")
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
                    Text("DroidLink iOS Companion v\(DroidLinkAppMetadata.appVersion)")
                        .font(.footnote.weight(.semibold))
                    Text("Wire Protocol v\(DroidLinkAppMetadata.protocolVersion) • \(DroidLinkAppMetadata.attributionLine)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            }
        }
        .navigationTitle("Workspace")
    }
}
