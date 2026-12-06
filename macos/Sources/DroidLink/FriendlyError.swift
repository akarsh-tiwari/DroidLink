import AppKit

/// Human-friendly error presentation with technical details available on demand.
struct FriendlyError {
    var title: String
    var advice: String
    var details: String = ""

    static func phoneNotFound(details: String = "") -> FriendlyError {
        FriendlyError(
            title: "Android phone not found.",
            advice: """
            Check:
            • Open DroidLink on your Android phone (same Wi-Fi), or
            • Plug in your USB-C cable with USB debugging ON in Developer options.
            If you rebooted the phone, unlock it or pair once from DroidLink Dashboard → Devices.
            """,
            details: details)
    }

    static func unauthorized(details: String = "") -> FriendlyError {
        FriendlyError(
            title: "Your phone is waiting for permission.",
            advice: "Unlock your Android phone and tap “Allow” on the USB debugging prompt (tick “Always allow from this computer”), then try again.",
            details: details)
    }

    static func localNetworkBlocked(details: String = "") -> FriendlyError {
        FriendlyError(
            title: "macOS is blocking local network access.",
            advice: """
            Open System Settings → Privacy & Security → Local Network and switch DroidLink ON. \
            If it is already ON, toggle it OFF and ON once, then reconnect.
            USB connections continue working regardless.
            """,
            details: details)
    }

    static func looksBlockedByMacOS(_ adbOutput: String) -> Bool {
        adbOutput.localizedCaseInsensitiveContains("No route to host")
    }

    static let toolsMissing = FriendlyError(
        title: "scrcpy or adb is missing.",
        advice: """
        DroidLink bundles scrcpy and adb when built with `./build.sh`, or uses trusted Homebrew binaries.
        Install via Homebrew if needed:
          brew install scrcpy
          brew install --cask android-platform-tools
        """)

    static func fromScrcpy(exitCode: Int32, output: String) -> FriendlyError {
        let text = output.lowercased()

        if text.contains("unauthorized") {
            return .unauthorized(details: output)
        }
        if text.contains("injecting input") || text.contains("inject_events") || text.contains("securityexception") {
            return FriendlyError(
                title: "The phone blocked mouse/keyboard control.",
                advice: "If using Xiaomi/POCO, enable “USB debugging (Security settings)” in Developer options, then restart mirroring. On Motorola/Pixel/Samsung Android 13+, standard USB debugging grants full input control.",
                details: output)
        }
        if text.contains("could not find any adb device") || text.contains("no devices")
            || text.contains("device offline") || text.contains("not found") {
            return .phoneNotFound(details: output)
        }
        if exitCode == 2 {
            return FriendlyError(
                title: "Connection to your Android phone was interrupted.",
                advice: "DroidLink will reconnect automatically when your phone returns to USB or Wi-Fi.",
                details: output)
        }
        return FriendlyError(
            title: "Screen Mirroring stopped unexpectedly.",
            advice: "Try switching Quality to “Low Latency (Wi-Fi)” or replugging USB. Click “Show Details” for scrcpy diagnostics.",
            details: output)
    }

    @MainActor
    func present() {
        NSApp.activate()
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = advice
        alert.addButton(withTitle: "OK")
        if !details.isEmpty { alert.addButton(withTitle: "Show Details") }

        if alert.runModal() == .alertSecondButtonReturn {
            FriendlyError.showDetails(details)
        }
    }

    @MainActor
    static func showDetails(_ text: String) {
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = "Diagnostics"
        alert.informativeText = "Technical output (kept in memory only, never persisted to disk):"

        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 560, height: 260))
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        let textView = NSTextView(frame: scroll.bounds)
        textView.isEditable = false
        textView.isSelectable = true
        textView.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        textView.string = text.isEmpty ? "(no output)" : text
        textView.autoresizingMask = [.width]
        scroll.documentView = textView
        alert.accessoryView = scroll

        alert.addButton(withTitle: "Close")
        alert.runModal()
    }

    @MainActor
    static func info(_ title: String, _ message: String) {
        NSApp.activate()
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }
}
