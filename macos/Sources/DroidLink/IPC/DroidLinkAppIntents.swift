// Built with DroidLink by Vaibhav Tripathi.

import Foundation
#if canImport(AppIntents) && os(macOS)
import AppIntents

/// Native macOS 14+ Spotlight & Apple Shortcuts action: Send Mac Clipboard to Paired Android (`[FEAT-9]`).
@available(macOS 14.0, *)
public struct SendClipboardToPhoneIntent: AppIntent {
    public static let title: LocalizedStringResource = "Send Clipboard to Android"
    public static let description = IntentDescription("Pushes your current Mac clipboard to your paired Android device over mTLS.")
    public static let openAppWhenRun: Bool = false

    public init() {}

    @MainActor
    public func perform() async throws -> some IntentResult & ProvidesDialog {
        let message = LocalIpcActionRouter.shared.performQuickAction(.sendClipboard)
        return .result(dialog: IntentDialog(stringLiteral: message))
    }
}

/// Native macOS 14+ Spotlight & Apple Shortcuts action: Lock Mac Screen (`[FEAT-9]`).
@available(macOS 14.0, *)
public struct LockMacIntent: AppIntent {
    public static let title: LocalizedStringResource = "Lock Mac via DroidLink"
    public static let description = IntentDescription("Immediately locks your Mac screen.")
    public static let openAppWhenRun: Bool = false

    public init() {}

    @MainActor
    public func perform() async throws -> some IntentResult & ProvidesDialog {
        let message = LocalIpcActionRouter.shared.performQuickAction(.lockMac)
        return .result(dialog: IntentDialog(stringLiteral: message))
    }
}

/// Native macOS 14+ Spotlight & Apple Shortcuts action: Ring / Find My Phone (`[FEAT-9]`).
@available(macOS 14.0, *)
public struct RingPhoneIntent: AppIntent {
    public static let title: LocalizedStringResource = "Ring Paired Android Phone"
    public static let description = IntentDescription("Rings your paired Android phone at full volume to help you locate it.")
    public static let openAppWhenRun: Bool = false

    public init() {}

    @MainActor
    public func perform() async throws -> some IntentResult & ProvidesDialog {
        let message = LocalIpcActionRouter.shared.performQuickAction(.ringPhone)
        return .result(dialog: IntentDialog(stringLiteral: message))
    }
}

/// Native macOS 14+ Spotlight & Apple Shortcuts action: Launch Phone App in Single-App Mirror (`[FEAT-9]`).
@available(macOS 14.0, *)
public struct LaunchPhoneAppInMirrorIntent: AppIntent {
    public static let title: LocalizedStringResource = "Launch Phone App in Mirror"
    public static let description = IntentDescription("Launches a specific Android app into a Zero-ADB Single-App Mirror session.")
    public static let openAppWhenRun: Bool = true

    @Parameter(title: "Android Package Name")
    public var packageName: String

    public init() {}

    public init(packageName: String) {
        self.packageName = packageName
    }

    @MainActor
    public func perform() async throws -> some IntentResult & ProvidesDialog {
        let outcome = LocalIpcActionRouter.shared.launchSingleAppMirror(packageName: packageName)
        return .result(dialog: IntentDialog(stringLiteral: outcome.message))
    }
}

/// Native macOS 14+ Spotlight & Apple Shortcuts action: Scan Document from Android Phone (`[FEAT-9]`).
@available(macOS 14.0, *)
public struct ScanDocumentFromPhoneIntent: AppIntent {
    public static let title: LocalizedStringResource = "Scan Document from Android"
    public static let description = IntentDescription("Opens the Continuity Document Scanner on your paired Android phone and streams the PDF back to Mac.")
    public static let openAppWhenRun: Bool = false

    public init() {}

    @MainActor
    public func perform() async throws -> some IntentResult & ProvidesDialog {
        let message = LocalIpcActionRouter.shared.performQuickAction(.scanDocument)
        return .result(dialog: IntentDialog(stringLiteral: message))
    }
}

@available(macOS 14.0, *)
public struct DroidLinkAppShortcuts: AppShortcutsProvider {
    public static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: SendClipboardToPhoneIntent(),
            phrases: [
                "Send clipboard with \(.applicationName)",
                "Push clipboard to Android in \(.applicationName)"
            ],
            shortTitle: "Send Clipboard",
            systemImageName: "doc.on.clipboard"
        )
        AppShortcut(
            intent: LockMacIntent(),
            phrases: [
                "Lock Mac with \(.applicationName)"
            ],
            shortTitle: "Lock Mac",
            systemImageName: "lock.fill"
        )
        AppShortcut(
            intent: RingPhoneIntent(),
            phrases: [
                "Ring my phone with \(.applicationName)",
                "Find my Android in \(.applicationName)"
            ],
            shortTitle: "Ring Phone",
            systemImageName: "bell.and.waves.left.and.right.fill"
        )
        AppShortcut(
            intent: LaunchPhoneAppInMirrorIntent(),
            phrases: [
                "Mirror phone app with \(.applicationName)"
            ],
            shortTitle: "Mirror Phone App",
            systemImageName: "iphone.and.arrow.forward"
        )
        AppShortcut(
            intent: ScanDocumentFromPhoneIntent(),
            phrases: [
                "Scan document with \(.applicationName)"
            ],
            shortTitle: "Scan Document",
            systemImageName: "doc.viewfinder"
        )
    }
}
#endif
