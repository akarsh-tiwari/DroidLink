// Built with DroidLink by Vaibhav Tripathi.

import Combine
import DroidLinkCore
import Foundation
#if os(macOS)
import AppKit
import ApplicationServices
import CoreGraphics
#endif

/// `[FEAT-16]` Strictly allowlisted macOS Touch Macro Deck action identifiers.
/// Arbitrary shell strings or unverified commands are NEVER accepted or executed.
public enum MacroDeckBuiltInAction: String, CaseIterable, Codable, Sendable {
    case muteConferenceMic = "mute_conference_mic"
    case toggleVirtualCam = "toggle_virtual_cam"
    case captureScreenshot = "capture_screenshot"
    case splitWindowLeft = "split_window_left"
    case splitWindowRight = "split_window_right"
    case toggleDarkMode = "toggle_dark_mode"
    case toggleCaffeine = "toggle_caffeine"
    case mediaPlayPause = "media_play_pause"
    case volumeUp = "volume_up"
    case volumeDown = "volume_down"
    case volumeMute = "volume_mute"
    case vsCodeBuild = "vscode_build"
    case runAllowedShortcut = "run_shortcut"
}

public enum MacroDeckAllowlistDecision: Equatable, Sendable {
    case allowed(action: MacroDeckBuiltInAction, shortcutName: String?)
    case rejected(reason: String)
}

/// Deterministic allowlist validator for Touch Macro Deck requests.
/// Prevents command injection, flag injection, path traversal, and unauthorized Shortcuts execution.
public enum MacroDeckAllowlistValidator: Sendable {
    private static let maxShortcutNameLength = 64

    public static func isSafeShortcutName(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= maxShortcutNameLength else { return false }
        if trimmed.hasPrefix("-") || trimmed.contains("..") {
            return false
        }
        // Strictly permit ASCII letters, digits, space, underscore, hyphen, and period.
        for scalar in trimmed.unicodeScalars {
            let v = scalar.value
            let isAlphaNum = (v >= 0x30 && v <= 0x39) || (v >= 0x41 && v <= 0x5A) || (v >= 0x61 && v <= 0x7A)
            let isAllowedPunct = v == 0x20 || v == 0x5F || v == 0x2D || v == 0x2E
            if !(isAlphaNum || isAllowedPunct) {
                return false
            }
        }
        return true
    }

    public static func validate(
        actionKind: String,
        argument: String?,
        allowedShortcuts: Set<String>
    ) -> MacroDeckAllowlistDecision {
        let normalized = actionKind.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let action = MacroDeckBuiltInAction(rawValue: normalized) else {
            return .rejected(reason: "Action '\(actionKind)' is not in the DroidLink Macro Deck allowlist")
        }

        if action == .runAllowedShortcut {
            guard let rawName = argument?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawName.isEmpty else {
                return .rejected(reason: "Shortcut name is required")
            }
            guard isSafeShortcutName(rawName) else {
                return .rejected(reason: "Shortcut name contains disallowed characters")
            }
            guard allowedShortcuts.contains(rawName) else {
                return .rejected(reason: "Shortcut '\(rawName)' is not in the Mac allowlist")
            }
            return .allowed(action: .runAllowedShortcut, shortcutName: rawName)
        }

        // Built-in actions ignore arbitrary arguments to eliminate injection surfaces.
        return .allowed(action: action, shortcutName: nil)
    }
}

/// Execution outcome returned by a Macro Deck action handler.
public struct MacroDeckExecutionOutcome: Equatable, Sendable {
    public let success: Bool
    public let isActive: Bool?
    public let feedbackMessage: String

    public init(success: Bool, isActive: Bool? = nil, feedbackMessage: String) {
        self.success = success
        self.isActive = isActive
        self.feedbackMessage = feedbackMessage
    }
}

/// `[FEAT-16]` macOS Touch Macro Deck ("Stream Deck Mode") executor & live state publisher.
/// Validates every incoming `macro_deck_trigger` against `MacroDeckAllowlistValidator`,
/// executes built-in macOS actions or explicitly allowlisted Shortcuts via safe argv invocation,
/// and pushes `macro_deck_result` + updated `macro_deck_state` badges back to Android/iOS.
@MainActor
public final class MacroDeckActionExecutor: ObservableObject, DroidLinkFeatureModule {

    public static let allowedShortcutsKey = "droidlink.macro_deck.allowed_shortcuts.v31"

    public let handledTypes: Set<MessageType> = [
        .macroDeckTrigger,
        .macroDeckState
    ]

    @Published public private(set) var deckState: MacroDeckStatePayload
    @Published public private(set) var allowedShortcuts: Set<String>
    @Published public private(set) var lastFeedbackMessage: String?

    private weak var router: DroidLinkTransportRouter?
    private let defaults: UserDefaults
    private var activeToggleStates: [String: Bool] = [:]

    /// Optional hooks wired by `DroidLinkAppState` to integrate with live Mac subsystems.
    public var onToggleCaffeine: (@MainActor () -> Bool)?
    public var onToggleVirtualCam: (@MainActor () -> Bool)?
    public var onMediaCommand: (@MainActor (String) -> Bool)?
    public var onScreenshotCaptured: (@MainActor (URL, String) -> Void)?

    /// Optional custom performer for deterministic unit tests.
    private let customPerformer: (@MainActor (MacroDeckBuiltInAction, String?) -> MacroDeckExecutionOutcome)?

    public init(
        router: DroidLinkTransportRouter? = nil,
        defaults: UserDefaults = .standard,
        initialAllowedShortcuts: Set<String>? = nil,
        customPerformer: (@MainActor (MacroDeckBuiltInAction, String?) -> MacroDeckExecutionOutcome)? = nil
    ) {
        self.router = router
        self.defaults = defaults
        self.customPerformer = customPerformer
        let resolvedAllowedShortcuts: Set<String>
        if let initialAllowedShortcuts {
            resolvedAllowedShortcuts = Set(initialAllowedShortcuts.filter { MacroDeckAllowlistValidator.isSafeShortcutName($0) })
        } else {
            let stored = defaults.stringArray(forKey: Self.allowedShortcutsKey) ?? ["Morning Workspace"]
            resolvedAllowedShortcuts = Set(stored.filter { MacroDeckAllowlistValidator.isSafeShortcutName($0) })
        }
        self.allowedShortcuts = resolvedAllowedShortcuts
        self.deckState = Self.buildDefaultDeck(activeStates: [:], allowedShortcuts: resolvedAllowedShortcuts)
    }

    public func attach(router: DroidLinkTransportRouter) {
        self.router = router
    }

    @discardableResult
    public func allowShortcut(named rawName: String) -> Bool {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard MacroDeckAllowlistValidator.isSafeShortcutName(trimmed) else { return false }
        allowedShortcuts.insert(trimmed)
        persistAllowedShortcuts()
        rebuildDeckState()
        return true
    }

    public func removeAllowedShortcut(named name: String) {
        allowedShortcuts.remove(name)
        persistAllowedShortcuts()
        rebuildDeckState()
    }

    public func setToggleActive(_ active: Bool, forButtonId buttonId: String) {
        activeToggleStates[buttonId] = active
        rebuildDeckState()
    }

    public func broadcastDeckState(toDeviceId targetDeviceId: String? = nil) async {
        rebuildDeckState()
        try? await router?.send(
            type: .macroDeckState,
            payload: deckState,
            toDeviceId: targetDeviceId
        )
    }

    public func handle(envelope: RawWireEnvelope) async {
        switch envelope.type {
        case .macroDeckState:
            await broadcastDeckState(toDeviceId: envelope.deviceId)

        case .macroDeckTrigger:
            guard let trigger = try? envelope.decodePayload(MacroDeckTriggerPayload.self) else { return }
            let result = executeTrigger(trigger, requesterDeviceId: envelope.deviceId)
            lastFeedbackMessage = result.feedbackMessage
            try? await router?.send(
                type: .macroDeckResult,
                payload: result,
                toDeviceId: envelope.deviceId
            )
            if result.success {
                await broadcastDeckState(toDeviceId: envelope.deviceId)
            }

        default:
            break
        }
    }

    /// Executes a validated `MacroDeckTriggerPayload` and returns the wire-ready acknowledgment.
    public func executeTrigger(
        _ trigger: MacroDeckTriggerPayload,
        requesterDeviceId: String = "local"
    ) -> MacroDeckResultPayload {
        // Resolve actionKind from deck catalog when trigger references a known buttonId,
        // or treat buttonId directly as actionKind when custom/direct trigger is sent.
        let matchedButton = deckState.buttons.first(where: { $0.buttonId == trigger.buttonId })
        let candidateActionKind = matchedButton?.actionKind ?? trigger.buttonId
        let candidateArgument = trigger.argument ?? (matchedButton?.actionKind == MacroDeckBuiltInAction.runAllowedShortcut.rawValue ? matchedButton?.badgeText : nil)

        let decision = MacroDeckAllowlistValidator.validate(
            actionKind: candidateActionKind,
            argument: candidateArgument,
            allowedShortcuts: allowedShortcuts
        )

        switch decision {
        case .rejected(let reason):
            return MacroDeckResultPayload(
                invocationId: trigger.invocationId,
                buttonId: trigger.buttonId,
                success: false,
                isActive: activeToggleStates[trigger.buttonId],
                feedbackMessage: reason
            )

        case .allowed(let action, let shortcutName):
            let outcome: MacroDeckExecutionOutcome
            if let customPerformer {
                outcome = customPerformer(action, shortcutName)
            } else {
                outcome = performBuiltInAction(
                    action,
                    buttonId: trigger.buttonId,
                    shortcutName: shortcutName,
                    requesterDeviceId: requesterDeviceId
                )
            }
            if outcome.success, let active = outcome.isActive {
                activeToggleStates[trigger.buttonId] = active
                rebuildDeckState()
            }
            return MacroDeckResultPayload(
                invocationId: trigger.invocationId,
                buttonId: trigger.buttonId,
                success: outcome.success,
                isActive: outcome.isActive ?? activeToggleStates[trigger.buttonId],
                feedbackMessage: outcome.feedbackMessage
            )
        }
    }

    private func persistAllowedShortcuts() {
        defaults.set(Array(allowedShortcuts).sorted(), forKey: Self.allowedShortcutsKey)
    }

    private func rebuildDeckState() {
        deckState = Self.buildDefaultDeck(activeStates: activeToggleStates, allowedShortcuts: allowedShortcuts)
    }

    public static func buildDefaultDeck(
        activeStates: [String: Bool],
        allowedShortcuts: Set<String>
    ) -> MacroDeckStatePayload {
        var buttons: [MacroDeckButtonItem] = [
            MacroDeckButtonItem(
                buttonId: "mute_mic",
                label: "Mute Mic",
                iconName: "mic.slash.fill",
                accentHex: "#EF4444",
                actionKind: MacroDeckBuiltInAction.muteConferenceMic.rawValue,
                isToggle: true,
                isActive: activeStates["mute_mic"] ?? false,
                badgeText: (activeStates["mute_mic"] ?? false) ? "MUTED" : "LIVE"
            ),
            MacroDeckButtonItem(
                buttonId: "virtual_cam",
                label: "Virtual Cam",
                iconName: "video.fill",
                accentHex: "#10B981",
                actionKind: MacroDeckBuiltInAction.toggleVirtualCam.rawValue,
                isToggle: true,
                isActive: activeStates["virtual_cam"] ?? false,
                badgeText: (activeStates["virtual_cam"] ?? false) ? "ON AIR" : "OFF"
            ),
            MacroDeckButtonItem(
                buttonId: "screenshot",
                label: "Screenshot",
                iconName: "camera.viewfinder",
                accentHex: "#38BDF8",
                actionKind: MacroDeckBuiltInAction.captureScreenshot.rawValue,
                isToggle: false,
                isActive: false,
                badgeText: "MAC"
            ),
            MacroDeckButtonItem(
                buttonId: "split_left",
                label: "Split Left",
                iconName: "rectangle.lefthalf.filled",
                accentHex: "#6366F1",
                actionKind: MacroDeckBuiltInAction.splitWindowLeft.rawValue,
                isToggle: false,
                isActive: false,
                badgeText: "50%"
            ),
            MacroDeckButtonItem(
                buttonId: "split_right",
                label: "Split Right",
                iconName: "rectangle.righthalf.filled",
                accentHex: "#6366F1",
                actionKind: MacroDeckBuiltInAction.splitWindowRight.rawValue,
                isToggle: false,
                isActive: false,
                badgeText: "50%"
            ),
            MacroDeckButtonItem(
                buttonId: "dark_mode",
                label: "Dark Mode",
                iconName: "moon.stars.fill",
                accentHex: "#8B5CF6",
                actionKind: MacroDeckBuiltInAction.toggleDarkMode.rawValue,
                isToggle: true,
                isActive: activeStates["dark_mode"] ?? false,
                badgeText: (activeStates["dark_mode"] ?? false) ? "DARK" : "LIGHT"
            ),
            MacroDeckButtonItem(
                buttonId: "caffeine",
                label: "Caffeine",
                iconName: "cup.and.saucer.fill",
                accentHex: "#F59E0B",
                actionKind: MacroDeckBuiltInAction.toggleCaffeine.rawValue,
                isToggle: true,
                isActive: activeStates["caffeine"] ?? false,
                badgeText: (activeStates["caffeine"] ?? false) ? "AWAKE" : "IDLE"
            ),
            MacroDeckButtonItem(
                buttonId: "media_play_pause",
                label: "Play / Pause",
                iconName: "playpause.fill",
                accentHex: "#10B981",
                actionKind: MacroDeckBuiltInAction.mediaPlayPause.rawValue,
                isToggle: false,
                isActive: false,
                badgeText: "MEDIA"
            ),
            MacroDeckButtonItem(
                buttonId: "volume_down",
                label: "Vol -",
                iconName: "speaker.wave.1.fill",
                accentHex: "#38BDF8",
                actionKind: MacroDeckBuiltInAction.volumeDown.rawValue,
                isToggle: false,
                isActive: false,
                badgeText: "-10%"
            ),
            MacroDeckButtonItem(
                buttonId: "volume_up",
                label: "Vol +",
                iconName: "speaker.wave.3.fill",
                accentHex: "#38BDF8",
                actionKind: MacroDeckBuiltInAction.volumeUp.rawValue,
                isToggle: false,
                isActive: false,
                badgeText: "+10%"
            ),
            MacroDeckButtonItem(
                buttonId: "vscode_build",
                label: "VS Code Build",
                iconName: "hammer.fill",
                accentHex: "#0EA5E9",
                actionKind: MacroDeckBuiltInAction.vsCodeBuild.rawValue,
                isToggle: false,
                isActive: false,
                badgeText: "⌘⇧B"
            )
        ]

        if let firstShortcut = allowedShortcuts.sorted().first {
            buttons.append(
                MacroDeckButtonItem(
                    buttonId: "shortcut_primary",
                    label: firstShortcut,
                    iconName: "sparkles",
                    accentHex: "#EC4899",
                    actionKind: MacroDeckBuiltInAction.runAllowedShortcut.rawValue,
                    isToggle: false,
                    isActive: false,
                    badgeText: firstShortcut
                )
            )
        }

        return MacroDeckStatePayload(
            deckId: "default",
            profileName: "DroidLink Studio Deck",
            columns: 4,
            rows: 3,
            buttons: buttons
        )
    }

    private func performBuiltInAction(
        _ action: MacroDeckBuiltInAction,
        buttonId: String,
        shortcutName: String?,
        requesterDeviceId: String
    ) -> MacroDeckExecutionOutcome {
        #if os(macOS)
        switch action {
        case .muteConferenceMic:
            // Toggle macOS system input volume between 0 and previous level safely via static osascript.
            let nextMuted = !(activeToggleStates[buttonId] ?? false)
            let script = nextMuted ? "set volume input volume 0" : "set volume input volume 80"
            let ok = Self.runStaticExecutable("/usr/bin/osascript", arguments: ["-e", script])
            return MacroDeckExecutionOutcome(
                success: ok,
                isActive: ok ? nextMuted : activeToggleStates[buttonId],
                feedbackMessage: ok ? (nextMuted ? "Mac microphone muted" : "Mac microphone live") : "Unable to toggle microphone"
            )

        case .toggleVirtualCam:
            if let onToggleVirtualCam {
                let active = onToggleVirtualCam()
                return MacroDeckExecutionOutcome(
                    success: true,
                    isActive: active,
                    feedbackMessage: active ? "Virtual Cam enabled" : "Virtual Cam stopped"
                )
            }
            let next = !(activeToggleStates[buttonId] ?? false)
            return MacroDeckExecutionOutcome(
                success: true,
                isActive: next,
                feedbackMessage: next ? "Virtual Cam active" : "Virtual Cam idle"
            )

        case .captureScreenshot:
            let tempURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("DroidLink_MacroShot_\(Int(Date().timeIntervalSince1970)).png")
            let ok = Self.runStaticExecutable("/usr/sbin/screencapture", arguments: ["-x", tempURL.path])
            if ok && FileManager.default.fileExists(atPath: tempURL.path) {
                onScreenshotCaptured?(tempURL, requesterDeviceId)
                return MacroDeckExecutionOutcome(
                    success: true,
                    isActive: nil,
                    feedbackMessage: "Captured Mac screenshot"
                )
            }
            return MacroDeckExecutionOutcome(
                success: false,
                isActive: nil,
                feedbackMessage: "Screen Recording permission required"
            )

        case .splitWindowLeft:
            let ok = Self.tileFrontmostWindow(leftHalf: true)
            return MacroDeckExecutionOutcome(
                success: ok,
                isActive: nil,
                feedbackMessage: ok ? "Tiled active window to left half" : "Enable Accessibility to tile windows"
            )

        case .splitWindowRight:
            let ok = Self.tileFrontmostWindow(leftHalf: false)
            return MacroDeckExecutionOutcome(
                success: ok,
                isActive: nil,
                feedbackMessage: ok ? "Tiled active window to right half" : "Enable Accessibility to tile windows"
            )

        case .toggleDarkMode:
            let out = Self.runStaticExecutableWithOutput(
                "/usr/bin/osascript",
                arguments: ["-e", "tell application \"System Events\" to tell appearance preferences\nset dark mode to not dark mode\nreturn dark mode\nend tell"]
            )
            let isDark = out?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "true"
            return MacroDeckExecutionOutcome(
                success: out != nil,
                isActive: isDark,
                feedbackMessage: isDark ? "Mac Dark Mode enabled" : "Mac Light Mode enabled"
            )

        case .toggleCaffeine:
            if let onToggleCaffeine {
                let awake = onToggleCaffeine()
                return MacroDeckExecutionOutcome(
                    success: true,
                    isActive: awake,
                    feedbackMessage: awake ? "Caffeine Keep Awake ON" : "Caffeine Keep Awake OFF"
                )
            }
            let next = !(activeToggleStates[buttonId] ?? false)
            return MacroDeckExecutionOutcome(
                success: true,
                isActive: next,
                feedbackMessage: next ? "Caffeine ON" : "Caffeine OFF"
            )

        case .mediaPlayPause:
            let ok = onMediaCommand?("play_pause") ?? Self.postKeyChord(keyCode: 0x31, flags: [])
            return MacroDeckExecutionOutcome(success: ok, isActive: nil, feedbackMessage: "Toggled Play / Pause")

        case .volumeUp:
            let ok = onMediaCommand?("volume_up") ?? Self.runStaticExecutable(
                "/usr/bin/osascript",
                arguments: ["-e", "set volume output volume ((output volume of (get volume settings)) + 10)"]
            )
            return MacroDeckExecutionOutcome(success: ok, isActive: nil, feedbackMessage: "Volume increased")

        case .volumeDown:
            let ok = onMediaCommand?("volume_down") ?? Self.runStaticExecutable(
                "/usr/bin/osascript",
                arguments: ["-e", "set volume output volume ((output volume of (get volume settings)) - 10)"]
            )
            return MacroDeckExecutionOutcome(success: ok, isActive: nil, feedbackMessage: "Volume decreased")

        case .volumeMute:
            let out = Self.runStaticExecutableWithOutput(
                "/usr/bin/osascript",
                arguments: ["-e", "set m to output muted of (get volume settings)\nset volume output muted (not m)\nreturn not m"]
            )
            let isMuted = out?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "true"
            return MacroDeckExecutionOutcome(
                success: out != nil,
                isActive: isMuted,
                feedbackMessage: isMuted ? "Mac audio muted" : "Mac audio unmuted"
            )

        case .vsCodeBuild:
            // Sends Cmd+Shift+B directly to the active HID event tap (keyCode 0x0B = 'b').
            let ok = Self.postKeyChord(keyCode: 0x0B, flags: [.maskCommand, .maskShift])
            return MacroDeckExecutionOutcome(
                success: ok,
                isActive: nil,
                feedbackMessage: ok ? "Triggered VS Code Build (⌘⇧B)" : "Enable Accessibility for keyboard macros"
            )

        case .runAllowedShortcut:
            guard let name = shortcutName else {
                return MacroDeckExecutionOutcome(success: false, isActive: nil, feedbackMessage: "Missing shortcut name")
            }
            // Invokes /usr/bin/shortcuts directly with argv array — zero shell parsing.
            let ok = Self.runStaticExecutable("/usr/bin/shortcuts", arguments: ["run", name])
            return MacroDeckExecutionOutcome(
                success: ok,
                isActive: nil,
                feedbackMessage: ok ? "Ran Shortcut '\(name)'" : "Shortcut '\(name)' failed"
            )
        }
        #else
        return MacroDeckExecutionOutcome(success: false, isActive: nil, feedbackMessage: "Unsupported platform")
        #endif
    }

    #if os(macOS)
    private static func runStaticExecutable(_ path: String, arguments: [String]) -> Bool {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: path)
        proc.arguments = arguments
        proc.standardOutput = Pipe()
        proc.standardError = Pipe()
        do {
            try proc.run()
            proc.waitUntilExit()
            return proc.terminationStatus == 0
        } catch {
            return false
        }
    }

    private static func runStaticExecutableWithOutput(_ path: String, arguments: [String]) -> String? {
        let proc = Process()
        let outPipe = Pipe()
        proc.executableURL = URL(fileURLWithPath: path)
        proc.arguments = arguments
        proc.standardOutput = outPipe
        proc.standardError = Pipe()
        do {
            try proc.run()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0 else { return nil }
            let data = outPipe.fileHandleForReading.readDataToEndOfFile()
            return String(data: data, encoding: .utf8)
        } catch {
            return nil
        }
    }

    private static func postKeyChord(keyCode: CGKeyCode, flags: CGEventFlags) -> Bool {
        guard AXIsProcessTrusted() else { return false }
        guard let src = CGEventSource(stateID: .hidSystemState),
              let down = CGEvent(keyboardEventSource: src, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: src, virtualKey: keyCode, keyDown: false) else {
            return false
        }
        down.flags = flags
        up.flags = flags
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
        return true
    }

    private static func tileFrontmostWindow(leftHalf: Bool) -> Bool {
        guard AXIsProcessTrusted(),
              let frontApp = NSWorkspace.shared.frontmostApplication,
              let screen = NSScreen.main else {
            return false
        }
        let appElement = AXUIElementCreateApplication(frontApp.processIdentifier)
        var focusedWindowRef: CFTypeRef?
        let copyStatus = AXUIElementCopyAttributeValue(
            appElement,
            kAXFocusedWindowAttribute as CFString,
            &focusedWindowRef
        )
        guard copyStatus == .success,
              let rawWindow = focusedWindowRef,
              CFGetTypeID(rawWindow) == AXUIElementGetTypeID() else {
            return false
        }
        let windowElement = unsafeBitCast(rawWindow, to: AXUIElement.self)
        let visible = screen.visibleFrame
        let fullHeight = screen.frame.height
        let halfWidth = floor(visible.width / 2.0)
        var origin = CGPoint(
            x: leftHalf ? visible.minX : (visible.minX + halfWidth),
            y: fullHeight - visible.maxY
        )
        var size = CGSize(width: halfWidth, height: visible.height)

        guard let posVal = AXValueCreate(.cgPoint, &origin),
              let sizeVal = AXValueCreate(.cgSize, &size) else {
            return false
        }
        let s1 = AXUIElementSetAttributeValue(windowElement, kAXPositionAttribute as CFString, posVal)
        let s2 = AXUIElementSetAttributeValue(windowElement, kAXSizeAttribute as CFString, sizeVal)
        return s1 == .success || s2 == .success
    }
    #endif
}
