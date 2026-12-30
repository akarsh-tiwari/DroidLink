// Built with DroidLink by Vaibhav Tripathi.

import Foundation
import SwiftUI

public struct WhatsNewHighlight: Identifiable, Sendable {
    public let id: String
    public let symbol: String
    public let title: String
    public let subtitle: String

    public init(id: String, symbol: String, title: String, subtitle: String) {
        self.id = id
        self.symbol = symbol
        self.title = title
        self.subtitle = subtitle
    }
}

/// Single source of truth for the current release's post-update "What's New" state.
/// Shows ONLY the current release (`3.1.0`) — never prior version history.
public enum WhatsNewVersionStore {
    public static let currentVersion = "3.1.0"
    public static let lastSeenKey = "lastSeenWhatsNewVersion"

    public static let currentReleaseHighlights: [WhatsNewHighlight] = [
        WhatsNewHighlight(
            id: "feat_23_remote_desktop",
            symbol: "desktopcomputer",
            title: "Mac Remote Desktop & Headless Mac mini (FEAT-23)",
            subtitle: "Control your Mac or headless Mac mini over mTLS 1.3 with virtual display support and Privacy Curtain."
        ),
        WhatsNewHighlight(
            id: "feat_24_github_updater",
            symbol: "arrow.triangle.2.circlepath.circle.fill",
            title: "In-App GitHub Release Updater (FEAT-24)",
            subtitle: "Zero-telemetry release checks with SHA-256 verification, automatically paused in LAN-Only Strict Mode."
        ),
        WhatsNewHighlight(
            id: "feat_11_vpn_routing",
            symbol: "network",
            title: "Direct Tailscale & WireGuard Routing (FEAT-11)",
            subtitle: "Prioritizes USB Direct, LAN, and Mesh VPN peers while blocking cloud relays and honoring LAN-Only Strict Mode."
        ),
        WhatsNewHighlight(
            id: "feat_4_5_sidecar_control",
            symbol: "display.2",
            title: "Sidecar Display & Universal Control (FEAT-4 / FEAT-5)",
            subtitle: "Low-latency hardware HEVC extended display with stylus pressure and cross-screen cursor sharing."
        ),
        WhatsNewHighlight(
            id: "feat_8_bio_auth",
            symbol: "touchid",
            title: "Biometric Mac sudo / SSH Approvals (FEAT-8)",
            subtitle: "Approve single-use 30-second Mac authentication prompts with hardware-backed ECDSA P-256 signatures."
        ),
        WhatsNewHighlight(
            id: "eco_privacy_diagnostics",
            symbol: "leaf.fill",
            title: "Eco Power, Privacy Shield & Diagnostics",
            subtitle: "Event-driven idle efficiency, sensitive-app blackout exclusions, offline queueing, and redacted diagnostic bundles."
        )
    ]

    public static func shouldShowOnLaunch(
        defaults: UserDefaults = .standard,
        installedVersion: String = currentVersion
    ) -> Bool {
        defaults.string(forKey: lastSeenKey) != installedVersion
    }

    public static func markSeen(
        defaults: UserDefaults = .standard,
        installedVersion: String = currentVersion
    ) {
        defaults.set(installedVersion, forKey: lastSeenKey)
    }
}

public struct WhatsNewModalView: View {
    public let onDismiss: () -> Void

    public init(onDismiss: @escaping () -> Void) {
        self.onDismiss = onDismiss
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Image(systemName: "sparkles.rectangle.stack.fill")
                    .font(.system(size: 28))
                    .foregroundStyle(ContinuityTheme.skyBlue)
                    .frame(width: 48, height: 48)
                    .background(
                        ContinuityTheme.skyBlue.opacity(0.14),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                    )
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text("What's New in v\(WhatsNewVersionStore.currentVersion)")
                        .font(.title2.bold())
                    Text("Current release highlights only • Zero Cloud • mTLS 1.3")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(20)

            Divider()

            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(WhatsNewVersionStore.currentReleaseHighlights) { item in
                        HStack(alignment: .top, spacing: 12) {
                            Image(systemName: item.symbol)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(ContinuityTheme.skyBlue)
                                .frame(width: 34, height: 34)
                                .background(ContinuityTheme.skyBlue.opacity(0.14), in: Circle())
                                .accessibilityHidden(true)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title)
                                    .font(.headline)
                                Text(item.subtitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(12)
                        .background(
                            ContinuityTheme.cardSurface,
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(ContinuityTheme.hairlineBorder, lineWidth: 1)
                        )
                        .accessibilityElement(children: .combine)
                    }
                }
                .padding(18)
            }
            .frame(maxHeight: 390)

            Divider()

            HStack {
                Text("Built with DroidLink by Vaibhav Tripathi")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Continue to DroidLink v\(WhatsNewVersionStore.currentVersion)") {
                    onDismiss()
                }
                .buttonStyle(.borderedProminent)
                .tint(ContinuityTheme.skyBlue)
                .keyboardShortcut(.defaultAction)
                .accessibilityLabel("Continue to DroidLink version \(WhatsNewVersionStore.currentVersion)")
            }
            .padding(16)
        }
        .frame(width: 560)
        .background(ContinuityTheme.canvas)
    }
}

public struct LicenseAndCreditsView: View {
    public init() {}

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.seal.fill")
                    .foregroundStyle(ContinuityTheme.emerald)
                    .accessibilityHidden(true)
                Text("License & Credits")
                    .font(.headline)
            }
            Text("DroidLink v\(WhatsNewVersionStore.currentVersion) — Created by Vaibhav Tripathi. Source-Available Dual License: Free for personal & non-commercial use with attribution; commercial use requires a royalty license.")
                .font(.subheadline)
                .foregroundStyle(.primary)
            Text("Attribution: \"Built with DroidLink by Vaibhav Tripathi\" (Personal/Non-Commercial) • \"Powered by DroidLink — Created by Vaibhav Tripathi\" (Commercial).")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            ContinuityTheme.cardSurface,
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(ContinuityTheme.hairlineBorder, lineWidth: 1)
        )
    }
}
