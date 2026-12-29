// Built with DroidLink by Vaibhav Tripathi.

import SwiftUI
import UIKit

/// User-selectable appearance mode unified across DroidLink v3.1.0 (Obsidian Dark default + Alabaster Light).
public enum DroidLinkAppearanceMode: String, CaseIterable, Identifiable, Sendable {
    case obsidianDark = "obsidian_dark"
    case alabasterLight = "alabaster_light"
    case system = "system"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .obsidianDark: return "Obsidian Dark"
        case .alabasterLight: return "Alabaster Light"
        case .system: return "System Auto"
        }
    }

    public var preferredColorScheme: ColorScheme? {
        switch self {
        case .obsidianDark: return .dark
        case .alabasterLight: return .light
        case .system: return nil
        }
    }
}

/// Shared observable appearance store for iOS Companion v3.1.0.
@MainActor
public final class DroidLinkThemeSettings: ObservableObject {
    public static let shared = DroidLinkThemeSettings()
    private static let storageKey = "droidlink.ios.appearanceMode.v31"

    @Published public var mode: DroidLinkAppearanceMode {
        didSet {
            UserDefaults.standard.set(mode.rawValue, forKey: Self.storageKey)
        }
    }

    public var preferredColorScheme: ColorScheme? {
        mode.preferredColorScheme
    }

    public init(defaults: UserDefaults = .standard) {
        let raw = defaults.string(forKey: Self.storageKey) ?? DroidLinkAppearanceMode.obsidianDark.rawValue
        self.mode = DroidLinkAppearanceMode(rawValue: raw) ?? .obsidianDark
    }

    public func toggleObsidianAlabaster() {
        mode = (mode == .alabasterLight) ? .obsidianDark : .alabasterLight
    }
}

/// DroidLink v3.1.0 unified Obsidian-Slate Dark / Alabaster Light design system for iOS 16+.
/// Dark mode: #0B0F17 obsidian-slate canvas, #131A26 elevated cards, #1E293B 1px hairline borders,
/// #10B981 crisp emerald live connection indicators, and #38BDF8 subtle sky-blue active highlights.
/// Light mode: #F8FAFC alabaster canvas, #FFFFFF bento cards, #E2E8F0 hairline borders.
public enum DroidLinkTheme {
    private static func adaptive(dark: UIColor, light: UIColor) -> Color {
        Color(UIColor { traits in
            traits.userInterfaceStyle == .dark ? dark : light
        })
    }

    public static let canvas = adaptive(
        dark: UIColor(red: 0.043, green: 0.059, blue: 0.090, alpha: 1.0),   // #0B0F17
        light: UIColor(red: 0.973, green: 0.980, blue: 0.988, alpha: 1.0)  // #F8FAFC
    )

    public static let cardSurface = adaptive(
        dark: UIColor(red: 0.075, green: 0.102, blue: 0.149, alpha: 1.0),  // #131A26
        light: UIColor(red: 1.000, green: 1.000, blue: 1.000, alpha: 1.0)  // #FFFFFF
    )

    public static let elevatedSurface = adaptive(
        dark: UIColor(red: 0.094, green: 0.133, blue: 0.196, alpha: 1.0),  // #182232
        light: UIColor(red: 0.945, green: 0.961, blue: 0.976, alpha: 1.0)  // #F1F5F9
    )

    public static let hairlineBorder = adaptive(
        dark: UIColor(red: 0.118, green: 0.161, blue: 0.231, alpha: 1.0),  // #1E293B
        light: UIColor(red: 0.886, green: 0.910, blue: 0.941, alpha: 1.0)  // #E2E8F0
    )

    public static let skyBlue = adaptive(
        dark: UIColor(red: 0.220, green: 0.741, blue: 0.973, alpha: 1.0),  // #38BDF8
        light: UIColor(red: 0.008, green: 0.518, blue: 0.780, alpha: 1.0)  // #0284C7
    )

    public static let cobalt = skyBlue
    public static let emerald = Color(red: 0.063, green: 0.725, blue: 0.506) // #10B981
    public static let amber = Color(red: 0.961, green: 0.620, blue: 0.043)   // #F59E0B
    public static let crimson = Color(red: 0.937, green: 0.267, blue: 0.267) // #EF4444
    public static let slateMuted = Color.secondary
    public static let cardCornerRadius: CGFloat = 18
    public static let hairlineOpacity: Double = 1.0
}

public struct DroidLinkCard<Content: View>: View {
    private let padding: CGFloat
    private let borderColor: Color?
    private let content: Content

    public init(
        padding: CGFloat = 16,
        borderColor: Color? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.padding = padding
        self.borderColor = borderColor
        self.content = content()
    }

    public var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: DroidLinkTheme.cardCornerRadius, style: .continuous)
                    .fill(DroidLinkTheme.cardSurface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: DroidLinkTheme.cardCornerRadius, style: .continuous)
                    .strokeBorder(borderColor ?? DroidLinkTheme.hairlineBorder, lineWidth: 1)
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

/// Event-driven zero-polling RTT latency sparkline rendered via SwiftUI Canvas.
public struct DroidLinkRttSparklineView: View {
    public let samplesMs: [Int]
    public let accentColor: Color

    public init(samplesMs: [Int], accentColor: Color = DroidLinkTheme.emerald) {
        self.samplesMs = samplesMs
        self.accentColor = accentColor
    }

    public var body: some View {
        Canvas { context, size in
            let data = samplesMs.count >= 2 ? samplesMs.map(Double.init) : [8.0, 6.0, 9.0, 5.0, 7.0, 6.0]
            let maxVal = max(10.0, data.max() ?? 20.0)
            let minVal = min(maxVal - 1.0, data.min() ?? 0.0)
            let span = max(1.0, maxVal - minVal)
            let stepX = data.count > 1 ? size.width / CGFloat(data.count - 1) : size.width

            var line = Path()
            for (index, value) in data.enumerated() {
                let x = CGFloat(index) * stepX
                let normalized = (value - minVal) / span
                let y = size.height - (CGFloat(normalized) * size.height * 0.78 + size.height * 0.11)
                if index == 0 {
                    line.move(to: CGPoint(x: x, y: y))
                } else {
                    line.addLine(to: CGPoint(x: x, y: y))
                }
            }
            context.stroke(
                line,
                with: .color(accentColor),
                style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round)
            )
        }
        .frame(height: 36)
        .accessibilityLabel("Live RTT latency trend")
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
