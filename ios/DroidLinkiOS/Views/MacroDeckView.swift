// Built with DroidLink by Vaibhav Tripathi.

import DroidLinkCore
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

#if os(iOS)
/// `[FEAT-16]` iPhone & iPad Touch Macro Deck ("Stream Deck Mode") Bento Grid.
/// Mirrors Android & macOS allowlisted macro actions with live active-state badges,
/// tactile haptic feedback, and Protocol V2 `macro_deck_trigger` / `macro_deck_result` sync.
public struct MacroDeckView: View {
    @EnvironmentObject private var manager: IOSConnectionManager

    public init() {}

    @State private var isEditing = false
    @State private var newShortcutName = ""

    private let columns = [
        GridItem(.adaptive(minimum: 145), spacing: 12)
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                headerCard

                if isEditing {
                    customizeSection
                } else {
                    LazyVGrid(columns: columns, spacing: 12) {
                        ForEach(manager.visibleMacroButtons, id: \.buttonId) { button in
                            macroTile(button)
                        }
                    }
                }
            }
            .padding()
        }
        .background(DroidLinkTheme.canvas.ignoresSafeArea())
        .onAppear {
            manager.requestMacroDeckSync()
        }
    }

    private var headerCard: some View {
        DroidLinkCard {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Touch Macro Deck")
                        .font(.headline)
                    Text(manager.lastMacroFeedback ?? "Allowlisted Mac macros synced over mTLS 1.3")
                        .font(.caption)
                        .foregroundStyle(DroidLinkTheme.slateMuted)
                        .lineLimit(1)
                }
                Spacer()
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        isEditing.toggle()
                    }
                } label: {
                    Label(isEditing ? "Done" : "Edit", systemImage: isEditing ? "checkmark" : "slider.horizontal.3")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityLabel(isEditing ? "Finish customizing macro deck" : "Customize macro deck")
            }
        }
    }

    private func macroTile(_ button: MacroDeckButtonItem) -> some View {
        let accent = colorFromHex(button.accentHex)
        let active = button.isActive

        return Button {
            triggerHaptic(active ? .medium : .light)
            manager.triggerMacroButton(button)
        } label: {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    ZStack {
                        Circle()
                            .fill(accent.opacity(active ? 0.28 : 0.14))
                            .frame(width: 34, height: 34)
                        Image(systemName: sfSymbol(for: button.iconName))
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(accent)
                    }
                    Spacer()
                    Text(button.badgeText ?? (active ? "ON" : "READY"))
                        .font(.caption2.weight(.bold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            Capsule()
                                .fill(active ? accent : DroidLinkTheme.elevatedSurface)
                        )
                        .foregroundStyle(active ? Color.white : DroidLinkTheme.slateMuted)
                        .lineLimit(1)
                }

                Text(button.label)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(14)
            .frame(minHeight: 104, alignment: .topLeading)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(active ? accent.opacity(0.18) : DroidLinkTheme.cardSurface)
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .stroke(active ? accent : DroidLinkTheme.hairlineBorder, lineWidth: active ? 1.5 : 1)
                    )
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(button.label) macro\(active ? ", active" : "")")
    }

    private var customizeSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            DroidLinkCard {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Add Allowlisted Mac Shortcut")
                        .font(.subheadline.weight(.semibold))
                    HStack(spacing: 8) {
                        TextField("Exact Shortcut name", text: $newShortcutName)
                            .textFieldStyle(.roundedBorder)
                            .autocorrectionDisabled()
                        Button("Add") {
                            if manager.addAllowlistedMacroShortcut(newShortcutName) {
                                newShortcutName = ""
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(DroidLinkTheme.emerald)
                        .disabled(newShortcutName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }

            DroidLinkCard {
                VStack(spacing: 8) {
                    ForEach(Array(manager.macroDeckButtons.enumerated()), id: \.element.buttonId) { idx, btn in
                        HStack(spacing: 10) {
                            Image(systemName: sfSymbol(for: btn.iconName))
                                .foregroundStyle(colorFromHex(btn.accentHex))
                                .frame(width: 22)
                            Text(btn.label)
                                .font(.subheadline)
                            Spacer()
                            Button {
                                manager.moveMacroButton(buttonId: btn.buttonId, offset: -1)
                            } label: {
                                Image(systemName: "chevron.up")
                            }
                            .buttonStyle(.borderless)
                            .disabled(idx == 0)

                            Button {
                                manager.moveMacroButton(buttonId: btn.buttonId, offset: 1)
                            } label: {
                                Image(systemName: "chevron.down")
                            }
                            .buttonStyle(.borderless)
                            .disabled(idx == manager.macroDeckButtons.count - 1)

                            Toggle("", isOn: Binding(
                                get: { !manager.hiddenMacroButtonIds.contains(btn.buttonId) },
                                set: { manager.setMacroButtonVisible($0, buttonId: btn.buttonId) }
                            ))
                            .labelsHidden()
                        }
                        if idx < manager.macroDeckButtons.count - 1 {
                            Divider()
                        }
                    }

                    Button(role: .destructive) {
                        manager.resetMacroDeckDefaults()
                    } label: {
                        Label("Reset Defaults", systemImage: "arrow.counterclockwise")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .padding(.top, 6)
                }
            }
        }
    }

    private func triggerHaptic(_ style: UIImpactFeedbackGenerator.FeedbackStyle) {
        #if canImport(UIKit)
        UIImpactFeedbackGenerator(style: style).impactOccurred()
        #endif
    }

    private func sfSymbol(for raw: String) -> String {
        switch raw.lowercased() {
        case "mic_off", "mic.slash.fill": return "mic.slash.fill"
        case "videocam", "video.fill": return "video.fill"
        case "screenshot", "camera.viewfinder": return "camera.viewfinder"
        case "split_left", "rectangle.lefthalf.filled": return "rectangle.lefthalf.filled"
        case "split_right", "rectangle.righthalf.filled": return "rectangle.righthalf.filled"
        case "dark_mode", "moon.stars.fill": return "moon.stars.fill"
        case "coffee", "cup.and.saucer.fill": return "cup.and.saucer.fill"
        case "play_pause", "playpause.fill": return "playpause.fill"
        case "volume_down", "speaker.wave.1.fill": return "speaker.wave.1.fill"
        case "volume_up", "speaker.wave.3.fill": return "speaker.wave.3.fill"
        case "build", "hammer.fill": return "hammer.fill"
        default: return "sparkles"
        }
    }

    private func colorFromHex(_ hex: String?) -> Color {
        guard let hex else { return DroidLinkTheme.skyBlue }
        let clean = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        guard clean.count == 6, let rgb = UInt64(clean, radix: 16) else {
            return DroidLinkTheme.skyBlue
        }
        let r = Double((rgb >> 16) & 0xFF) / 255.0
        let g = Double((rgb >> 8) & 0xFF) / 255.0
        let b = Double(rgb & 0xFF) / 255.0
        return Color(red: r, green: g, blue: b)
    }
}
#endif
