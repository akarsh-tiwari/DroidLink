import SwiftUI

/// DroidLink First-Run Setup & Onboarding Guide (zero telemetry, local-only).
@MainActor
final class SetupGuide: ObservableObject {
    static let shared = SetupGuide()

    enum PhoneStatus: Equatable {
        case looking
        case notFound
        case waitingForAllow
        case ready(String)

        static func from(_ devices: [Device], continuityPeer: String? = nil) -> PhoneStatus {
            let ready = devices.filter(\.isReady)
            if ready.contains(where: { $0.connection == .usb }), continuityPeer != nil {
                return .ready("USB + Continuity TLS")
            }
            if ready.contains(where: { $0.connection == .usb }) { return .ready("USB cable") }
            if let continuityPeer { return .ready("Wi-Fi Continuity (\(continuityPeer))") }
            if ready.contains(where: { $0.connection == .wifi }) { return .ready("Wireless ADB") }
            if devices.contains(where: { $0.state == "unauthorized" }) { return .waitingForAllow }
            return .notFound
        }

        var isReady: Bool {
            if case .ready = self { return true }
            return false
        }
        var debuggingIsOn: Bool { isReady || self == .waitingForAllow }
    }

    @Published private(set) var phone = PhoneStatus.looking
    @Published private(set) var engineLine = "Checking…"
    let engineFound: Bool

    private var timer: Timer?

    private init() {
        engineFound = AppState.shared.toolsFound
    }

    init(engineFound: Bool, engineLine: String, phone: PhoneStatus) {
        self.engineFound = engineFound
        self.engineLine = engineLine
        self.phone = phone
    }

    func windowOpened() {
        describeEngine()
        check()
        timer?.invalidate()
        let timer = Timer(timeInterval: 2, repeats: true) { _ in
            Task { @MainActor in SetupGuide.shared.check() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func windowClosed() {
        timer?.invalidate()
        timer = nil
    }

    private func check() {
        let continuityPeer = AppState.shared.activeContinuityPeerName
        guard let adb = AppState.shared.adb else {
            phone = PhoneStatus.from([], continuityPeer: continuityPeer)
            return
        }
        Task {
            let devs = await adb.devices()
            phone = PhoneStatus.from(devs, continuityPeer: AppState.shared.activeContinuityPeerName)
        }
    }

    private func describeEngine() {
        guard let scrcpy = AppState.shared.scrcpyURL, let adb = AppState.shared.adb else {
            engineLine = "scrcpy/adb not found (install via `./build.sh` or Homebrew)"
            return
        }
        let place = ToolLocator.usesBuiltInScrcpy ? "bundled inside DroidLink.app" : "from Homebrew"
        engineLine = "Ready (\(place))"
        Task {
            let output = await ProcessRunner.run(scrcpy, ["--version"], environment: adb.environment, timeout: 5).stdout
            let words = output.split(separator: "\n").first?.split(separator: " ") ?? []
            if words.count >= 2, words[0] == "scrcpy" { engineLine = "scrcpy \(words[1]) (\(place))" }
        }
    }
}

@MainActor
final class SetupWindowController: NSObject, NSWindowDelegate {
    static let shared = SetupWindowController()
    private var window: NSWindow?

    func show() {
        if window == nil {
            let window = FilesWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 540),
                                     styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.title = "Welcome to DroidLink v\(AppState.appVersion)"
            window.isReleasedWhenClosed = false
            window.contentViewController = NSHostingController(
                rootView: SetupView().environmentObject(SetupGuide.shared))
            window.center()
            window.delegate = self
            self.window = window
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
        SetupGuide.shared.windowOpened()
    }

    func close() { window?.close() }

    func windowWillClose(_ notification: Notification) {
        SetupGuide.shared.windowClosed()
    }
}

struct SetupView: View {
    @EnvironmentObject private var guide: SetupGuide

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text("DROIDLINK").font(.caption.weight(.bold)).foregroundStyle(.tint)
                Text("Your Android. Your Mac. One Ecosystem.").font(.title2.bold())
                Text("Zero cloud accounts. Zero telemetry. End-to-end TLS local encryption.")
                    .foregroundStyle(.secondary)
            }

            step(1, "Install DroidLink on your Android phone", done: AppState.shared.continuityConnected) {
                Text("Install the DroidLink APK on your Android 13+ phone and grant Notification, Call/SMS, and Local Network permissions.")
                Button("Pair with QR Code…") {
                    SetupWindowController.shared.close()
                    PairingWindowController.shared.show()
                }
                .controlSize(.small)
            }

            step(2, "Screen Mirroring Engine (scrcpy + adb)", done: guide.engineFound, problem: !guide.engineFound) {
                Text(guide.engineLine)
                if !guide.engineFound {
                    Text("brew install scrcpy\nbrew install --cask android-platform-tools")
                        .font(.system(.callout, design: .monospaced))
                        .textSelection(.enabled)
                }
            }

            step(3, "Enable USB or Wireless Debugging (for Screen Mirroring)", done: guide.phone.isReady) {
                Text("On your phone: Settings → About phone → tap Build number 7 times → Developer options → enable USB debugging (or Wireless debugging).")
                Text(phoneLine).fontWeight(.medium)
            }

            Divider()

            HStack {
                Button("Open Dashboard") {
                    SetupWindowController.shared.close()
                    DashboardWindowController.shared.show()
                }
                Spacer()
                Button("Start Screen Mirroring") {
                    SetupWindowController.shared.close()
                    AppState.shared.mirror()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!guide.phone.isReady || !guide.engineFound)
            }
        }
        .padding(24)
        .frame(width: 560)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var phoneLine: String {
        switch guide.phone {
        case .looking:         return "Scanning USB and Bonjour (_droidlink._tcp)…"
        case .notFound:        return "Waiting for Android connection…"
        case .waitingForAllow: return "Tap “Allow” on your phone’s USB debugging prompt."
        case .ready(let link): return "Connected via \(link)."
        }
    }

    private func step<Content: View>(_ number: Int, _ title: String, done: Bool, problem: Bool = false,
                                     @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: done ? "checkmark.circle.fill"
                                   : (problem ? "exclamationmark.triangle.fill" : "\(number).circle.fill"))
                .font(.title2)
                .foregroundStyle(done ? Color.green : (problem ? Color.orange : Color.accentColor))
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.headline)
                content()
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}
