// Built with DroidLink by Vaibhav Tripathi.

import SwiftUI

/// DroidLink v2.5.0 unified light/dark visual design system for iOS 16+.
/// Matches macOS & Android brand tokens: Cobalt (#2563EB), Emerald (#10B981), translucent cards.
public enum DroidLinkTheme {
    public static let cobalt = Color(red: 0.15, green: 0.39, blue: 0.92)
    public static let emerald = Color(red: 0.06, green: 0.73, blue: 0.51)
    public static let amber = Color(red: 0.96, green: 0.62, blue: 0.04)
    public static let crimson = Color(red: 0.94, green: 0.27, blue: 0.27)
    public static let slateMuted = Color.secondary
    public static let cardCornerRadius: CGFloat = 16
    public static let hairlineOpacity: Double = 0.10
}

public struct DroidLinkCard<Content: View>: View {
    private let padding: CGFloat
    private let content: Content

    public init(padding: CGFloat = 16, @ViewBuilder content: () -> Content) {
        self.padding = padding
        self.content = content()
    }

    public var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: DroidLinkTheme.cardCornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: DroidLinkTheme.cardCornerRadius, style: .continuous)
                    .strokeBorder(Color.primary.opacity(DroidLinkTheme.hairlineOpacity), lineWidth: 1)
            )
    }
}

public struct StatusPillView: View {
    public let text: String
    public let color: Color
    public let icon: String?

    public init(text: String, color: Color, icon: String? = nil) {
        self.text = text
        self.color = color
        self.icon = icon
    }

    public var body: some View {
        HStack(spacing: 6) {
            if let icon {
                Image(systemName: icon)
                    .font(.caption2.weight(.semibold))
            } else {
                Circle()
                    .fill(color)
                    .frame(width: 7, height: 7)
            }
            Text(text)
                .font(.caption.weight(.semibold))
        }
        .foregroundStyle(color)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(color.opacity(0.14), in: Capsule())
    }
}

public enum ByteFormatting {
    public static func format(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useBytes, .useKB, .useMB, .useGB, .useTB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: max(0, bytes))
    }

    public static func formatSpeed(_ bytesPerSecond: Int64) -> String {
        guard bytesPerSecond > 0 else { return "0 KB/s" }
        return "\(format(bytesPerSecond))/s"
    }

    public static func formatDuration(seconds: Int64) -> String {
        guard seconds > 0 else { return "--" }
        let mins = seconds / 60
        let secs = seconds % 60
        if mins > 0 {
            return "\(mins)m \(secs)s"
        }
        return "\(secs)s"
    }
}
