import AppKit
import SwiftUI

/// Native macOS Menu Bar + Continuity Ecosystem Application (`DroidLink`).
@main
struct DroidLinkApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @ObservedObject private var state = AppState.shared

    var body: some Scene {
        MenuBarExtra {
            MenuContent()
                .environmentObject(state)
        } label: {
            HStack(spacing: 3) {
                Image(systemName: state.menuBarSymbol)
                if let bat = state.battery, state.continuityConnected {
                    Text("\(bat.percent)%")
                        .monospacedDigit()
                } else if state.showFPS, state.isMirroring, let fps = state.fps {
                    Text("\(fps.fps)")
                }
            }
        }
        .menuBarExtraStyle(.menu)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.servicesProvider = self
        AppState.shared.start()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationWillTerminate(_ notification: Notification) {
        AppState.shared.cleanupForQuit()
    }

    /// Supports dragging files from Finder directly onto `DroidLink.app`!
    func application(_ application: NSApplication, open urls: [URL]) {
        let files = urls.filter(\.isFileURL)
        if !files.isEmpty {
            Task { @MainActor in
                AppState.shared.sendFilesViaContinuity(files)
                DashboardWindowController.shared.show(selecting: .transfers)
            }
        }
    }

    /// Native macOS Finder Services handler (`Finder → Right Click → Quick Actions / Services → Send to Android with DroidLink`).
    @objc func sendToAndroidService(_ pboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        if let urls = pboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            Task { @MainActor in
                AppState.shared.sendFilesViaContinuity(urls)
            }
        } else if let str = pboard.string(forType: .string), !str.isEmpty {
            Task { @MainActor in
                if Validation.safeWebURL(str) != nil {
                    AppState.shared.sendURLToAndroid(str)
                } else {
                    AppState.shared.sendTextToAndroid(str)
                }
            }
        }
    }
}

struct MenuContent: View {
    @EnvironmentObject private var state: AppState

    var body: some View {
        Text("DroidLink — \(state.statusText)")
        if let battery = state.battery {
            Text(battery.menuLine)
        }
        if let latency = state.continuityLatencyMs, let link = state.continuityTransport {
            Text("Link: \(link.rawValue) · \(latency) ms RTT")
        } else if let quality = state.quality {
            Text(quality.summaryLine)
        }
        if let mirroring = state.mirroringLine {
            Text(mirroring)
        }
        if let recording = state.recordingFile {
            Text("🔴 Recording: \(recording.lastPathComponent)")
        }
        if let call = state.activeCall, call.state == .ringing {
            Divider()
            Text("📞 Incoming Call: \(call.callerName ?? call.phoneNumber)")
            if call.canAnswer {
                Button("Answer Call on Phone") { state.performCallAction(callId: call.callId, action: .answer) }
            }
            if call.canReject {
                Button("Decline Call") { state.performCallAction(callId: call.callId, action: .reject) }
            }
        }
        if let busy = state.busyMessage {
            Text("⏳ \(busy)")
        }

        Divider()

        Button("Open DroidLink Dashboard…") { state.showDashboard() }
            .keyboardShortcut("d")

        Button(state.isMirroring ? "Mirroring Active…" : "Screen Mirroring") { state.mirror() }
            .keyboardShortcut("m")
            .disabled(state.isMirroring || state.isBusy || !state.toolsFound)
        if state.isMirroring {
            Button("Stop Screen Mirroring") { state.stopMirroring() }
        }

        Button("Send Files to Android…") {
            DashboardWindowController.shared.show(selecting: .transfers)
        }
        Button("Browse Android Files (/sdcard)…") { state.showFiles() }
            .keyboardShortcut("f")

        Divider()

        Toggle("Universal Clipboard Sync", isOn: $state.clipboardSyncEnabled)
        Button("Push Mac Clipboard Now") { state.clipboardManager.pushCurrentClipboardNow() }
            .disabled(!state.continuityConnected)

        Toggle("Android Notification Sync", isOn: $state.notificationSyncEnabled)
        if !state.mirroredNotifications.isEmpty {
            Menu("Recent Notifications (\(state.mirroredNotifications.count))") {
                ForEach(state.mirroredNotifications.prefix(6)) { item in
                    Button("\(item.appName): \(item.title.isEmpty ? item.body : item.title)") {
                        DashboardWindowController.shared.show(selecting: .notifications)
                    }
                }
                Divider()
                Button("Open Notification Center…") {
                    DashboardWindowController.shared.show(selecting: .notifications)
                }
            }
        }

        Toggle("Receive with Quick Share", isOn: $state.quickShareOn)
        if let qsLine = state.quickShareLine {
            Text(qsLine)
        }

        Divider()

        Button("Take Android Screenshot") { state.takeScreenshot() }
            .keyboardShortcut("s")
            .disabled(state.adb == nil || state.isBusy)
        if state.recordingWanted {
            Button("Stop Screen Recording") { state.stopRecording() }
                .keyboardShortcut("r")
        } else {
            Button("Record Android Screen") { state.startRecording() }
                .keyboardShortcut("r")
                .disabled(!state.toolsFound || state.isBusy)
        }
        if let capture = state.lastCapture {
            Button("Reveal “\(capture.lastPathComponent)” in Finder") { state.showLastCapture() }
        }
        Menu("Open Android App") {
            AppsMenu()
        }
        .disabled(!state.toolsFound)

        Divider()

        Menu("Connection & Pairing") {
            Button("Pair Android Device (QR Code)…") { state.showPairing() }
            Button("Enable Wireless ADB via USB") { state.goWireless() }
                .disabled(!state.hasUSBDevice || state.isBusy)
            Button("Connect via Phone Hotspot") { state.connectHotspot() }
                .disabled(state.isBusy)
            if state.continuityConnected {
                Button("Disconnect Continuity Session") { state.disconnectContinuity() }
            }
            if state.wirelessActive {
                Button("Disconnect Wireless ADB") { state.disconnectWireless() }
            }
        }

        Menu("Mirroring Settings") {
            Picker("Quality", selection: $state.preset) {
                ForEach(QualityPreset.allCases) { preset in
                    Text(preset.title).tag(preset)
                }
            }
            Divider()
            Toggle("Pocket Mode (phone screen off)", isOn: $state.pocketMode)
            Toggle("Always on Top", isOn: $state.alwaysOnTop)
            Toggle("Audio Forwarding", isOn: $state.audio)
            Toggle("Hardware Keyboard (UHID)", isOn: $state.realKeyboard)
            Toggle("Show FPS", isOn: $state.showFPS)
        }

        Toggle("Launch at Login", isOn: Binding(
            get: { state.launchAtLogin },
            set: { state.setLaunchAtLogin($0) }
        ))

        Button("Setup Guide…") { state.showSetup() }
        if state.lastError != nil {
            Button("Show Last Error Details…") { state.showLastErrorDetails() }
        }

        Divider()

        Text("DroidLink v\(AppState.appVersion)")
        Button("Quit DroidLink") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}

struct AppsMenu: View {
    @EnvironmentObject private var state: AppState

    var body: some View {
        if state.isLoadingApps {
            Text("⏳ Loading Android apps…")
        } else if let apps = state.appsForCurrentPhone {
            let installed = apps.filter { !$0.builtIn }
            let builtIn = apps.filter(\.builtIn)
            ForEach(installed) { app in
                Button(app.name) { state.openApp(app) }
            }
            if !builtIn.isEmpty {
                if !installed.isEmpty { Divider() }
                Menu("System Apps") {
                    ForEach(builtIn) { app in
                        Button(app.name) { state.openApp(app) }
                    }
                }
            }
            Divider()
            Button("Reload App List") { state.loadApps() }
        } else if state.currentPhone == nil {
            Text("Connect USB or Wireless ADB first.")
        } else {
            Button("Load Installed Android Apps") { state.loadApps() }
        }
    }
}
