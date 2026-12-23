import Foundation
import SwiftUI

public enum WhatsNewVersionStore {
    public static let currentVersion = "3.0.0"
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

private let v2Features: [WhatsNewFeatureItem] = [
    WhatsNewFeatureItem(
        symbol: "rectangle.inset.filled.and.person.filled",
        title: "Zero-ADB Pro Mirroring: 60/120 FPS, Audio & Drag-Drop (v3.0.0)",
        subtitle: "Hardware H.264 MediaProjection streaming over mTLS 1.3 (port 47925) decoded via VideoToolbox with Accessibility touch/keyboard control, internal audio sync, and Finder drag-and-drop."
    ),
    WhatsNewFeatureItem(
        symbol: "sparkles.rectangle.stack.fill",
        title: "Continuity v3 Suite: Handoff, 2FA OTP, Quick Actions & Focus Timer (v3.0.0)",
        subtitle: "Cross-device URL/app Handoff, ephemeral 90-second 2FA OTP auto-bridge, allowlisted Mac Quick Actions, and synchronized Pomodoro Focus Timers across Android, macOS, and iOS."
    ),
    WhatsNewFeatureItem(
        symbol: "lock.shield.fill",
        title: "Encrypted Virtual Webcam & Token-Protected Web Companion (v3.0.0)",
        subtitle: "Port 47924 upgraded to pinned mTLS 1.3 with 1080p60 Pro controls, Web Companion hardened with PIN/QR tokens + disk streaming + WebSockets, and 10s LAN failover."
    ),
    WhatsNewFeatureItem(
        symbol: "cursorarrow.motionlines",
        title: "Wireless Trackpad & macOS Keyboard",
        subtitle: "Sub-15ms UDP/WebSocket trackpad with acceleration, smooth scroll, pinch-to-zoom, drag-and-drop, and macOS shortcuts."
    ),
    WhatsNewFeatureItem(
        symbol: "hifispeaker.and.homepodmini.fill",
        title: "Reverse Audio Streaming: Mac → Phone (v2.5.0)",
        subtitle: "Native ScreenCaptureKit audio-only capture streamed in low-latency Opus/PCM to Android speaker or Bluetooth headsets."
    ),
    WhatsNewFeatureItem(
        symbol: "mic.badge.plus",
        title: "Native Virtual Mic HAL Driver — No BlackHole (v2.5.0)",
        subtitle: "Self-contained DroidLinkAudio.driver CoreAudio plug-in with lock-free shared memory IPC and one-click installer."
    ),
    WhatsNewFeatureItem(
        symbol: "lock.shield.fill",
        title: "BLE Proximity Auto-Lock & Biometric Auto-Unlock (v2.5.0)",
        subtitle: "Kalman-filtered RSSI auto-lock with grace timer plus opt-in biometric-gated Keychain unlock."
    ),
    WhatsNewFeatureItem(
        symbol: "qrcode.viewfinder",
        title: "Mutual-TLS 1.3 & Fast CameraX QR Pairing",
        subtitle: "Compact dl2:// QR code with ECDSA P-256 certificate pinning and zero cloud accounts."
    ),
    WhatsNewFeatureItem(
        symbol: "arrow.triangle.2.circlepath",
        title: "Dual-Engine Auto-Reconnect",
        subtitle: "Automatic USB ADB (47931/47932) + Wi-Fi 5GHz (47921/47922) failover with 2s→4s→8s recovery."
    ),
    WhatsNewFeatureItem(
        symbol: "bell.badge.fill",
        title: "Notification & SMS/Call Sync",
        subtitle: "Live Android notification mirroring, inline SMS threads & replies, and incoming call banners."
    ),
    WhatsNewFeatureItem(
        symbol: "doc.on.clipboard.fill",
        title: "Universal Clipboard History",
        subtitle: "Encrypted bidirectional clipboard sync with multi-item searchable history across Mac and Android."
    ),
    WhatsNewFeatureItem(
        symbol: "folder.fill",
        title: "High-Speed TCP File & Folder Sync",
        subtitle: "Chunked SHA-256 verified AirDrop-style file/folder transfers plus Wi-Fi Auto Photo Backup."
    ),
    WhatsNewFeatureItem(
        symbol: "play.tv.fill",
        title: "Slide & Media Remote",
        subtitle: "Control Keynote/PowerPoint slides, Now Playing tracks, and Mac system volume from Android."
    ),
    WhatsNewFeatureItem(
        symbol: "video.fill",
        title: "Virtual Camera & Mic Bridge",
        subtitle: "Stream Android hardware H.264 video and low-latency PCM mic audio directly to macOS."
    ),
    WhatsNewFeatureItem(
        symbol: "iphone.radiowaves.left.and.right",
        title: "Find My Phone",
        subtitle: "Ring your phone at maximum volume with lockscreen alert & LED strobe even in silent mode."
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
                    Text("What's New in DroidLink v3.0.0")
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
                    ForEach(v2Features) { item in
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
                Button("Continue to DroidLink v3.0.0") {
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
            Text("DroidLink v3.0.0 — Created by Vaibhav Tripathi. Source-Available Dual License: Free for personal & non-commercial use with attribution; commercial use requires a royalty license.")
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
