import Foundation
import SwiftUI

public enum WhatsNewVersionStore {
    public static let currentVersion = "3.1.0"
    private static let key = "last_seen_version"

    public static func shouldShowOnLaunch(defaults: UserDefaults = .standard) -> Bool {
        defaults.string(forKey: key) != currentVersion
    }

    public static func markSeen(defaults: UserDefaults = .standard) {
        defaults.set(currentVersion, forKey: key)
    }
}

private struct WhatsNewFeatureItem: Identifiable {
    let id = UUID()
    let symbol: String
    let title: String
    let subtitle: String
}

private let v31Features: [WhatsNewFeatureItem] = [
    WhatsNewFeatureItem(
        symbol: "leaf.fill",
        title: "Smart Eco Power Engine & 0% Idle CPU (v3.1.0)",
        subtitle: "Event-driven IOKit USB Direct & NWPathMonitor networking, 15s burst discovery with quiet standby, display-sleep pausing, and 4-state Eco Power profiles for full macOS App Nap."
    ),
    WhatsNewFeatureItem(
        symbol: "lock.shield.fill",
        title: "Privacy Shield & Security Governance (v3.1.0)",
        subtitle: "Honors macOS ConcealedType & sensitive Android app exclusions, Mirroring Privacy Blackout/Blur, 60s clipboard auto-expire, LAN-Only Strict Mode, and tamper-evident local audit logs."
    ),
    WhatsNewFeatureItem(
        symbol: "key.fill",
        title: "Smart 60s OTP Auto-Fill, Browser Tab Handoff & Offline Queue (v3.1.0)",
        subtitle: "Instant 2FA OTP banners with 1-click copy/paste, seamless Mac ↔ Android browser tab handoff, and SHA-256 verified offline queueing for files, notes, and links."
    ),
    WhatsNewFeatureItem(
        symbol: "folder.badge.gearshape",
        title: "Zero-ADB Wireless File Browser & Protocol V2 Actions (v3.1.0)",
        subtitle: "Browse Android storage over mTLS 1.3 without Developer Options, dual-SIM SMS/call controls, guided Focus Shortcuts installer, and compact 31-byte BLE proximity beacons."
    ),
    WhatsNewFeatureItem(
        symbol: "stethoscope",
        title: "Diagnostics, Permission Health & Extension Circuit-Breaker (v3.1.0)",
        subtitle: "Live transport/mTLS/RTT telemetry, guided permission health checks, 1-click redacted diagnostic bundles, and automatic safe fallbacks if a Camera/Audio/FileProvider extension crashes."
    ),
    WhatsNewFeatureItem(
        symbol: "rectangle.inset.filled.and.person.filled",
        title: "Zero-ADB Pro Mirroring: 60/120 FPS, Audio & Drag-Drop",
        subtitle: "Hardware H.264 MediaProjection streaming over mTLS 1.3 (port 47925) decoded via VideoToolbox with Accessibility touch/keyboard control, internal audio sync, and Finder drag-and-drop."
    ),
    WhatsNewFeatureItem(
        symbol: "cursorarrow.motionlines",
        title: "Wireless Trackpad & macOS Keyboard",
        subtitle: "Sub-15ms UDP/WebSocket trackpad with acceleration, smooth scroll, pinch-to-zoom, drag-and-drop, and macOS shortcuts."
    ),
    WhatsNewFeatureItem(
        symbol: "hifispeaker.and.homepodmini.fill",
        title: "Reverse Audio Streaming: Mac → Phone",
        subtitle: "Native ScreenCaptureKit audio-only capture streamed in low-latency Opus/PCM to Android speaker or Bluetooth headsets."
    ),
    WhatsNewFeatureItem(
        symbol: "mic.badge.plus",
        title: "Native Virtual Mic HAL Driver — No BlackHole",
        subtitle: "Self-contained DroidLinkAudio.driver CoreAudio plug-in with lock-free shared memory IPC and one-click installer."
    ),
    WhatsNewFeatureItem(
        symbol: "qrcode.viewfinder",
        title: "Mutual-TLS 1.3 & Fast CameraX QR Pairing",
        subtitle: "Compact dl2:// QR code with ECDSA P-256 certificate pinning and zero cloud accounts."
    ),
    WhatsNewFeatureItem(
        symbol: "bell.badge.fill",
        title: "Notification & Dual-SIM SMS/Call Sync",
        subtitle: "Live Android notification mirroring with Protocol V2 inline replies, SMS threads, and call controls."
    ),
    WhatsNewFeatureItem(
        symbol: "doc.on.clipboard.fill",
        title: "Universal Clipboard History",
        subtitle: "Encrypted bidirectional clipboard sync with multi-item searchable history across Mac and Android."
    ),
    WhatsNewFeatureItem(
        symbol: "globe",
        title: "Web Companion",
        subtitle: "Local browser hub (port 47980) for instant QR file & clipboard sharing from iPhone or any browser."
    )
]

public struct WhatsNewModalView: View {
    public let onDismiss: () -> Void
    private let cobalt = Color(red: 0.15, green: 0.39, blue: 0.92)

    public init(onDismiss: @escaping () -> Void) {
        self.onDismiss = onDismiss
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Image(systemName: "sparkles.rectangle.stack.fill")
                    .font(.system(size: 30))
                    .foregroundStyle(cobalt)
                    .frame(width: 48, height: 48)
                    .background(cobalt.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                VStack(alignment: .leading, spacing: 2) {
                    Text("What's New in DroidLink v3.1.0")
                        .font(.title2.bold())
                    Text("Zero-Cloud Continuity Ecosystem • Mutual-TLS 1.3")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(20)

            Divider()

            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(v31Features) { item in
                        HStack(alignment: .top, spacing: 12) {
                            Image(systemName: item.symbol)
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(cobalt)
                                .frame(width: 32, height: 32)
                                .background(cobalt.opacity(0.12), in: Circle())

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
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
                        )
                    }
                }
                .padding(18)
            }
            .frame(maxHeight: 380)

            Divider()

            HStack {
                Text("Built with DroidLink by Vaibhav Tripathi")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Continue to DroidLink v3.1.0") {
                    onDismiss()
                }
                .buttonStyle(.borderedProminent)
                .tint(cobalt)
                .keyboardShortcut(.defaultAction)
            }
            .padding(16)
        }
        .frame(width: 560)
    }
}

public struct LicenseAndCreditsView: View {
    private let cobalt = Color(red: 0.15, green: 0.39, blue: 0.92)

    public init() {}

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.seal.fill")
                    .foregroundStyle(cobalt)
                Text("License & Credits")
                    .font(.headline)
            }
            Text("DroidLink v3.1.0 — Created by Vaibhav Tripathi. Source-Available Dual License: Free for personal & non-commercial use with attribution; commercial use requires a royalty license.")
                .font(.subheadline)
                .foregroundStyle(.primary)
            Text("Attribution: \"Built with DroidLink by Vaibhav Tripathi\" (Personal/Non-Commercial) • \"Powered by DroidLink — Created by Vaibhav Tripathi\" (Commercial).")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
        )
    }
}
