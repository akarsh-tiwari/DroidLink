// Built with DroidLink by Vaibhav Tripathi.

import Combine
import Foundation
#if canImport(SwiftUI)
import SwiftUI
#endif

/// `[FEAT-13]` Supported quick toggle actions in the macOS Menu Bar popover.
public enum MenuBarQuickToggleKind: String, CaseIterable, Codable, Identifiable, Sendable {
    case clipboardPush = "clipboard_push"
    case dndSync = "dnd_sync"
    case reverseAudio = "reverse_audio"
    case virtualCam = "virtual_cam"
    case instantHotspot = "instant_hotspot"
    case ecoProfile = "eco_profile"
    case lockOrRingPhone = "lock_or_ring_phone"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .clipboardPush: return "Clipboard Push"
        case .dndSync: return "DND Sync"
        case .reverseAudio: return "Reverse Audio"
        case .virtualCam: return "Virtual Cam"
        case .instantHotspot: return "Instant Hotspot"
        case .ecoProfile: return "Eco Profile"
        case .lockOrRingPhone: return "Ring Phone"
        }
    }

    public var symbolName: String {
        switch self {
        case .clipboardPush: return "doc.on.clipboard"
        case .dndSync: return "moon.fill"
        case .reverseAudio: return "hifispeaker.2.fill"
        case .virtualCam: return "video.fill"
        case .instantHotspot: return "personalhotspot"
        case .ecoProfile: return "leaf.fill"
        case .lockOrRingPhone: return "bell.and.waves.left.and.right.fill"
        }
    }

    public static let defaultOrder: [MenuBarQuickToggleKind] = [
        .clipboardPush,
        .dndSync,
        .reverseAudio,
        .virtualCam,
        .instantHotspot,
        .ecoProfile,
        .lockOrRingPhone
    ]
}

/// Persisted visibility and ordering entry for a single Menu Bar quick toggle.
public struct MenuBarQuickToggleEntry: Codable, Equatable, Identifiable, Sendable {
    public let kind: MenuBarQuickToggleKind
    public var isVisible: Bool

    public var id: String { kind.rawValue }

    public init(kind: MenuBarQuickToggleKind, isVisible: Bool = true) {
        self.kind = kind
        self.isVisible = isVisible
    }
}

/// Persists customizable user ordering and visibility for macOS Menu Bar Quick Toggles.
/// Event-driven and zero-polling; all changes flush immediately to `UserDefaults`.
@MainActor
public final class MenuBarQuickTogglesStore: ObservableObject {

    public static let storageKey = "droidlink.menubar.quick_toggles.v31"

    @Published public private(set) var entries: [MenuBarQuickToggleEntry]

    private let defaults: UserDefaults
    private let key: String

    public init(
        defaults: UserDefaults = .standard,
        storageKey: String = MenuBarQuickTogglesStore.storageKey
    ) {
        self.defaults = defaults
        self.key = storageKey
        self.entries = Self.loadEntries(from: defaults, key: storageKey)
    }

    public var visibleEntries: [MenuBarQuickToggleEntry] {
        entries.filter(\.isVisible)
    }

    public func isVisible(_ kind: MenuBarQuickToggleKind) -> Bool {
        entries.first(where: { $0.kind == kind })?.isVisible ?? true
    }

    public func setVisible(_ visible: Bool, for kind: MenuBarQuickToggleKind) {
        guard let idx = entries.firstIndex(where: { $0.kind == kind }) else { return }
        if entries[idx].isVisible == visible { return }
        entries[idx].isVisible = visible
        persist()
    }

    public func toggleVisibility(for kind: MenuBarQuickToggleKind) {
        setVisible(!isVisible(kind), for: kind)
    }

    public func move(fromIndex source: Int, toIndex destination: Int) {
        guard entries.indices.contains(source),
              destination >= 0,
              destination < entries.count,
              source != destination else {
            return
        }
        let item = entries.remove(at: source)
        entries.insert(item, at: destination)
        persist()
    }

    public func moveUp(_ kind: MenuBarQuickToggleKind) {
        guard let idx = entries.firstIndex(where: { $0.kind == kind }), idx > 0 else { return }
        move(fromIndex: idx, toIndex: idx - 1)
    }

    public func moveDown(_ kind: MenuBarQuickToggleKind) {
        guard let idx = entries.firstIndex(where: { $0.kind == kind }), idx + 1 < entries.count else { return }
        move(fromIndex: idx, toIndex: idx + 1)
    }

    public func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        var copy = entries
        var moving: [MenuBarQuickToggleEntry] = []
        for idx in source.sorted(by: >) {
            guard copy.indices.contains(idx) else { continue }
            moving.insert(copy.remove(at: idx), at: 0)
        }
        let removedBeforeDestination = source.filter { $0 < destination }.count
        let clampedDestination = max(0, min(copy.count, destination - removedBeforeDestination))
        copy.insert(contentsOf: moving, at: clampedDestination)
        entries = copy
        persist()
    }

    public func resetDefaults() {
        entries = MenuBarQuickToggleKind.defaultOrder.map { MenuBarQuickToggleEntry(kind: $0, isVisible: true) }
        persist()
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        defaults.set(data, forKey: key)
    }

    private static func loadEntries(from defaults: UserDefaults, key: String) -> [MenuBarQuickToggleEntry] {
        let defaultEntries = MenuBarQuickToggleKind.defaultOrder.map {
            MenuBarQuickToggleEntry(kind: $0, isVisible: true)
        }
        guard let data = defaults.data(forKey: key),
              let decoded = try? JSONDecoder().decode([MenuBarQuickToggleEntry].self, from: data),
              !decoded.isEmpty else {
            return defaultEntries
        }
        // Reconcile against canonical enum cases so newly introduced toggles are appended seamlessly.
        var seen = Set<MenuBarQuickToggleKind>()
        var reconciled: [MenuBarQuickToggleEntry] = []
        for entry in decoded where seen.insert(entry.kind).inserted {
            reconciled.append(entry)
        }
        for kind in MenuBarQuickToggleKind.defaultOrder where !seen.contains(kind) {
            reconciled.append(MenuBarQuickToggleEntry(kind: kind, isVisible: true))
        }
        return reconciled
    }
}

#if os(macOS) && canImport(SwiftUI)
/// Compact macOS Sequoia / Obsidian-Slate editor for reordering and showing/hiding Menu Bar quick toggles.
public struct MenuBarQuickTogglesCustomizeView: View {
    @ObservedObject var store: MenuBarQuickTogglesStore
    let onDone: () -> Void

    public init(store: MenuBarQuickTogglesStore, onDone: @escaping () -> Void) {
        self.store = store
        self.onDone = onDone
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Customize Quick Toggles", systemImage: "slider.horizontal.3")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                Spacer()
                Button("Reset") {
                    store.resetDefaults()
                }
                .buttonStyle(.plain)
                .font(.caption2.weight(.medium))
                .foregroundStyle(ContinuityTheme.skyBlue)

                Button("Done") {
                    onDone()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.mini)
            }

            VStack(spacing: 4) {
                ForEach(Array(store.entries.enumerated()), id: \.element.id) { index, entry in
                    HStack(spacing: 8) {
                        Image(systemName: entry.kind.symbolName)
                            .font(.caption)
                            .foregroundStyle(entry.isVisible ? ContinuityTheme.emerald : ContinuityTheme.subtleText)
                            .frame(width: 16)

                        Text(entry.kind.title)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(entry.isVisible ? Color.primary : ContinuityTheme.subtleText)

                        Spacer()

                        Button {
                            store.moveUp(entry.kind)
                        } label: {
                            Image(systemName: "chevron.up")
                                .font(.caption2)
                        }
                        .buttonStyle(.plain)
                        .disabled(index == 0)
                        .accessibilityLabel("Move \(entry.kind.title) up")

                        Button {
                            store.moveDown(entry.kind)
                        } label: {
                            Image(systemName: "chevron.down")
                                .font(.caption2)
                        }
                        .buttonStyle(.plain)
                        .disabled(index == store.entries.count - 1)
                        .accessibilityLabel("Move \(entry.kind.title) down")

                        Toggle("", isOn: Binding(
                            get: { entry.isVisible },
                            set: { store.setVisible($0, for: entry.kind) }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        .accessibilityLabel("Show \(entry.kind.title)")
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(ContinuityTheme.elevatedSurface.opacity(0.65))
                    )
                }
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(ContinuityTheme.cardSurface)
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(ContinuityTheme.hairlineBorder, lineWidth: 1)
                )
        )
    }
}
#endif
