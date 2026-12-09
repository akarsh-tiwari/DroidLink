import SwiftUI
import CoreImage

/// Android 11+ Wireless ADB Debugging QR & 6-digit Pairing (for scrcpy screen mirroring without a cable).
struct PairingQRCode: Equatable {
    static let prefix = "droidlink-"

    let name: String
    let password: String

    var text: String { "WIFI:T:ADB;S:\(name);P:\(password);;" }

    static func random() -> PairingQRCode {
        PairingQRCode(name: prefix + randomString(8, from: "abcdefghijkmnpqrstuvwxyz23456789"),
                      password: randomString(12, from: "ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnpqrstuvwxyz23456789"))
    }

    static func randomString(_ length: Int, from characters: String) -> String {
        let pool = Array(characters)
        var generator = SystemRandomNumberGenerator()
        return String((0..<length).map { _ in pool.randomElement(using: &generator)! })
    }

    private static let qrCIContext = CIContext(options: [.useSoftwareRenderer: true])

    static func generateQRImage(from payload: String, size: CGFloat, correctionLevel: String = "L") -> NSImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(payload.utf8), forKey: "inputMessage")
        filter.setValue(correctionLevel, forKey: "inputCorrectionLevel")
        guard let rawCode = filter.outputImage, rawCode.extent.width > 0 else { return nil }
        // Composite onto pure opaque white in CIImage space so Dark Mode / alpha compositing never greys modules.
        let whiteBG = CIImage(color: CIColor(red: 1, green: 1, blue: 1, alpha: 1)).cropped(to: rawCode.extent)
        let code = rawCode.composited(over: whiteBG)
        let scale = max(4, (size * 2 / code.extent.width).rounded(.down))
        let scaled = code.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let picture = qrCIContext.createCGImage(scaled, from: scaled.extent) else { return nil }
        return NSImage(cgImage: picture, size: NSSize(width: size, height: size))
    }

    func image(size: CGFloat) -> NSImage? {
        Self.generateQRImage(from: text, size: size, correctionLevel: "M")
    }
}

@MainActor
final class WirelessPairing: ObservableObject {
    static let shared = WirelessPairing(adb: { AppState.shared.adb },
                                        onConnected: { Task { await AppState.shared.refresh() } },
                                        mayRestartServer: { !AppState.shared.isMirroring })

    enum Step: Equatable {
        case looking
        case pairing(String)
        case connecting
        case connected(String)
        case pairedNotConnected
        case failed(String)
        case gaveUp

        var isOver: Bool {
            switch self {
            case .connected, .pairedNotConnected, .failed, .gaveUp: return true
            case .looking, .pairing, .connecting: return false
            }
        }
    }

    @Published private(set) var step = Step.looking
    @Published private(set) var qr = PairingQRCode.random()
    @Published private(set) var codeScreen: MDNSService?
    @Published private(set) var codeProblem: String?
    @Published var typedCode = ""
    @Published var typedAddress = ""
    @Published private(set) var details = ""
    @Published var codeMode = false
    @Published var selectedTab = 0

    private let adbProvider: () -> ADB?
    private let onConnected: () -> Void
    private let mayRestartServer: () -> Bool
    private var loop: Task<Void, Never>?
    private var busy = false
    private var restartedServer = false
    private var emptyLooks = 0
    private var triedWithQRPassword: Set<String> = []
    var lookInterval: Duration = .milliseconds(1500)
    var connectRounds = 15

    init(adb: @escaping () -> ADB?, onConnected: @escaping () -> Void = {},
         mayRestartServer: @escaping () -> Bool = { true }, step: Step = .looking) {
        adbProvider = adb
        self.onConnected = onConnected
        self.mayRestartServer = mayRestartServer
        self.step = step
    }

    func windowOpened() { startOver() }

    func windowClosed() {
        loop?.cancel()
        loop = nil
    }

    func startOver() {
        loop?.cancel()
        qr = .random()
        step = .looking
        codeScreen = nil
        codeProblem = nil
        typedCode = ""
        details = ""
        restartedServer = false
        emptyLooks = 0
        triedWithQRPassword = []
        loop = Task { [weak self] in
            let deadline = Date().addingTimeInterval(600)
            while !Task.isCancelled, Date() < deadline {
                guard let self else { return }
                if await self.lookOnce() { return }
                try? await Task.sleep(for: self.lookInterval)
            }
            if !Task.isCancelled, let self, !self.step.isOver { self.step = .gaveUp }
        }
    }

    @discardableResult
    func lookOnce() async -> Bool {
        if step.isOver { return true }
        guard step == .looking, !busy, let adb = adbProvider() else { return false }

        if let phone = await adb.devices().first(where: {
            $0.isReady && $0.connection == .wifi && $0.serial.contains("._adb-tls-connect._tcp")
        }) {
            step = .connected(phone.model.map { $0.replacingOccurrences(of: "_", with: " ") } ?? "your phone")
            onConnected()
            return true
        }

        let services = await adb.mdnsServices()
        guard step == .looking, !busy else { return step.isOver }
        await restartServerIfBlind(adb, foundNothing: services.isEmpty)

        if let scanned = services.first(where: { $0.kind == .pairing && $0.name == qr.name }) {
            await pair(adb, ip: scanned.ip, port: scanned.port, secret: qr.password, byCode: false)
            return step.isOver
        }
        let phoneNamed = services.first { $0.kind == .pairing && !$0.name.hasPrefix(PairingQRCode.prefix) }
        codeScreen = phoneNamed
        if let phoneNamed, !codeMode, !triedWithQRPassword.contains(phoneNamed.name) {
            triedWithQRPassword.insert(phoneNamed.name)
            await pair(adb, ip: phoneNamed.ip, port: phoneNamed.port, secret: qr.password, byCode: false, quietly: true)
            return step.isOver
        }
        return false
    }

    private func restartServerIfBlind(_ adb: ADB, foundNothing: Bool) async {
        emptyLooks = foundNothing ? emptyLooks + 1 : 0
        guard emptyLooks >= 6, !restartedServer, mayRestartServer() else { return }
        restartedServer = true
        _ = await adb.run(["kill-server"])
        await adb.startServer()
    }

    var cleanCode: String { typedCode.filter { $0.isASCII && $0.isNumber } }

    func pairWithCode() {
        Task { await pairWithCodeNow() }
    }

    func pairWithCodeNow() async {
        let code = cleanCode
        guard Validation.isPairingCode(code), !busy, step == .looking, let adb = adbProvider() else { return }
        let typed = Validation.privateHostPort(typedAddress.trimmingCharacters(in: .whitespaces))
        guard let address = codeScreen.map({ (ip: $0.ip, port: $0.port) }) ?? typed else {
            codeProblem = "Type the “IP address & Port” shown under the pairing code on your phone (e.g. 192.168.1.23:41443)."
            return
        }
        await pair(adb, ip: address.ip, port: address.port, secret: code, byCode: true)
    }

    func connectTyped() {
        guard !busy, let adb = adbProvider() else { return }
        guard let address = Validation.privateHostPort(typedAddress.trimmingCharacters(in: .whitespaces)) else {
            codeProblem = "Enter address as IP:port (e.g. 192.168.1.23:37199)"
            return
        }
        Task {
            busy = true
            defer { busy = false }
            let attempt = await adb.connect(ip: address.ip, port: address.port)
            details = attempt.output
            guard attempt.ok else {
                codeProblem = "That address didn’t respond. Verify Wireless Debugging IP & Port on your phone."
                return
            }
            codeProblem = nil
            step = .connecting
            await waitForConnection(adb, ip: address.ip, name: nil)
        }
    }

    private func pair(_ adb: ADB, ip: String, port: Int, secret: String, byCode: Bool, quietly: Bool = false) async {
        busy = true
        defer { busy = false }
        step = .pairing(ip)
        codeProblem = nil
        var attempt = await adb.pair(ip: ip, port: port, secret: secret)

        if !attempt.ok, FriendlyError.looksBlockedByMacOS(attempt.output), !restartedServer, mayRestartServer() {
            restartedServer = true
            _ = await adb.run(["kill-server"])
            await adb.startServer()
            try? await Task.sleep(for: .seconds(2))
            attempt = await adb.pair(ip: ip, port: port, secret: secret)
        }
        details = attempt.output

        guard attempt.ok else {
            if quietly, !FriendlyError.looksBlockedByMacOS(attempt.output) {
                step = .looking
                return
            }
            if FriendlyError.looksBlockedByMacOS(attempt.output) {
                step = .failed("macOS blocked Local Network access. Enable DroidLink in System Settings → Privacy & Security → Local Network, then click Try Again.")
            } else if byCode {
                step = .looking
                codeProblem = "Pairing code rejected. Check the 6 digits on your phone and try again."
            } else {
                step = .failed("Wireless ADB pairing was declined. Tap “Pair device with QR code” on your phone and click Try Again.")
            }
            return
        }
        step = .connecting
        await waitForConnection(adb, ip: ip, name: ADB.pairedName(attempt.output))
    }

    private func waitForConnection(_ adb: ADB, ip: String, name: String?) async {
        for round in 0..<connectRounds {
            let phone = await adb.devices().first { device in
                guard device.isReady, device.connection == .wifi else { return false }
                if let name, device.serial.hasPrefix(name) { return true }
                return ADB.ipAddress(ofSerial: device.serial) == ip
            }
            if let phone {
                step = .connected(phone.model.map { $0.replacingOccurrences(of: "_", with: " ") } ?? "your phone")
                onConnected()
                return
            }
            if round % 3 == 1 {
                for service in await adb.mdnsServices() where service.kind == .connect && service.ip == ip {
                    _ = await adb.connect(ip: service.ip, port: service.port)
                }
            }
            try? await Task.sleep(for: .seconds(1))
        }
        step = .pairedNotConnected
    }
}

@MainActor
final class PairingWindowController: NSObject, NSWindowDelegate {
    static let shared = PairingWindowController()
    private var window: NSWindow?

    func show() {
        if window == nil {
            let window = FilesWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 660),
                                     styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                     backing: .buffered, defer: false)
            window.title = "DroidLink v\(AppState.appVersion) — Instant Pairing"
            window.minSize = NSSize(width: 700, height: 580)
            window.isReleasedWhenClosed = false
            window.contentViewController = NSHostingController(
                rootView: PairingView()
                    .environmentObject(WirelessPairing.shared)
                    .environmentObject(AppState.shared))
            window.setContentSize(NSSize(width: 760, height: 660))
            window.center()
            window.delegate = self
            self.window = window
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
        WirelessPairing.shared.windowOpened()
        AppState.shared.refreshPairingQR()
    }

    func close() {
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        WirelessPairing.shared.windowClosed()
    }
}

struct PairingView: View {
    @EnvironmentObject private var pairing: WirelessPairing
    @EnvironmentObject private var state: AppState

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Picker("Pairing Mode", selection: $pairing.selectedTab) {
                    Text("DroidLink App Pairing (Continuity)").tag(0)
                    Text("Wireless ADB Pairing (Mirroring)").tag(1)
                }
                .pickerStyle(.segmented)

                if let prompt = state.pendingPairingPrompt {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Image(systemName: "lock.shield.fill").foregroundStyle(.green).font(.title2)
                            Text("Confirm Pairing with “\(prompt.deviceName)” (\(prompt.model))").font(.headline)
                        }
                        Text("Verify this 6-digit code matches your Android phone: **\(prompt.sasCode)**")
                        HStack(spacing: 12) {
                            Button("Accept & Trust Permanently") {
                                state.respondToPairingPrompt(prompt, accept: true)
                            }
                            .buttonStyle(.borderedProminent)
                            Button("Decline") {
                                state.respondToPairingPrompt(prompt, accept: false)
                            }
                        }
                    }
                    .padding(14)
                    .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 12))
                }

                if let err = state.continuityStatusError {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        Text(err).font(.callout)
                    }
                    .padding(10)
                    .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                }

                if pairing.selectedTab == 0 {
                    droidLinkCompanionTab
                } else {
                    wirelessADBTab
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minWidth: 600, minHeight: 520)
    }

    private var droidLinkCompanionTab: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Pair DroidLink Companion App").font(.title2.weight(.semibold))
                Text("Instant low-density QR lock, Zero-QR nearby Bonjour/UDP pairing, Universal Clipboard, AirDrop file & folder transfers, and Notification Continuity.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            if !state.discoveredPeers.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Nearby Devices Ready for 1-Tap Zero-QR Pairing", systemImage: "dot.radiowaves.left.and.right")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color(red: 0.15, green: 0.39, blue: 0.92))
                    ForEach(state.discoveredPeers) { peer in
                        HStack(spacing: 12) {
                            Image(systemName: "smartphone")
                                .font(.title3)
                                .foregroundStyle(Color(red: 0.15, green: 0.39, blue: 0.92))
                            VStack(alignment: .leading, spacing: 1) {
                                Text(peer.name).font(.subheadline.weight(.semibold))
                                Text("\(peer.model) · \(peer.transportHint)\(peer.hostIP.map { " · \($0)" } ?? "")")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("1-Tap Pair") {
                                state.pairWithDiscoveredPeer(peer)
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                        .padding(10)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)
                        )
                    }
                }
            }

            HStack(alignment: .top, spacing: 24) {
                // Pure #FFFFFF white card with generous 24pt quiet zone at 280x280pt (even in macOS Dark Mode)
                ZStack {
                    if let qrURI = state.droidLinkPairingURI,
                       let img = PairingQRCode.generateQRImage(from: qrURI, size: 280, correctionLevel: "L") {
                        Image(nsImage: img)
                            .interpolation(.none)
                            .antialiased(false)
                            .resizable()
                            .frame(width: 280, height: 280)
                    } else {
                        ProgressView().frame(width: 280, height: 280)
                    }
                }
                .padding(24)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(Color.black.opacity(0.10), lineWidth: 0.5)
                )
                .shadow(color: Color.black.opacity(0.10), radius: 12, x: 0, y: 4)
                .environment(\.colorScheme, .light)

                VStack(alignment: .leading, spacing: 10) {
                    Text("Scan QR Code").font(.headline)
                    Text("1. Open **DroidLink** on your Android phone.")
                        .font(.callout)
                    Text("2. Tap **Scan QR** and point your camera at the white card.")
                        .font(.callout)

                    Divider()

                    Text("Or Pair with 6-Digit Code").font(.headline)
                    VStack(alignment: .leading, spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Mac IP & Port").font(.caption).foregroundStyle(.secondary)
                            Text("\(state.localMacLANIP.isEmpty ? "192.168.1.2" : state.localMacLANIP):\(String(state.continuityPort))")
                                .font(.system(.callout, design: .monospaced).weight(.semibold))
                                .textSelection(.enabled)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text("6-Digit Confirmation Code").font(.caption).foregroundStyle(.secondary)
                            Text(state.droidLinkPairingPIN.isEmpty ? "------" : state.droidLinkPairingPIN)
                                .font(.system(size: 24, weight: .bold, design: .monospaced))
                                .foregroundStyle(Color(red: 0.15, green: 0.39, blue: 0.92))
                                .textSelection(.enabled)
                        }
                    }

                    Divider()

                    Text("Pinned ECDSA P-256 Digest:")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(state.shortCertificateFingerprint)
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)

                    Button("Refresh QR & Code") {
                        state.refreshPairingQR()
                    }
                    .controlSize(.small)
                }
            }

            if state.continuityConnected, let peer = state.activeContinuityPeerName {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.seal.fill")
                        .foregroundStyle(Color(red: 0.06, green: 0.72, blue: 0.50))
                        .font(.title3)
                    Text("Paired & Connected to \(peer) (\(state.transportBadgeText))")
                        .fontWeight(.semibold)
                }
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Broadcasting on Bonjour (_droidlink._tcp) & UDP beacon · Port \(String(state.continuityPort))")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var wirelessADBTab: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Pair Wireless Screen Mirroring (Android 11+)").font(.title2.bold())
                Text("Enables wireless scrcpy screen mirroring, keyboard, mouse, and audio without a USB cable.")
                    .foregroundStyle(.secondary)
            }

            HStack(alignment: .top, spacing: 24) {
                Group {
                    if let image = pairing.qr.image(size: 280) {
                        Image(nsImage: image)
                            .interpolation(.none)
                            .antialiased(false)
                            .resizable()
                            .frame(width: 280, height: 280)
                    } else {
                        Text("Use 6-digit code below.").frame(width: 280, height: 280)
                    }
                }
                .padding(24)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(Color.black.opacity(0.10), lineWidth: 0.5)
                )
                .environment(\.colorScheme, .light)
                .opacity(pairing.step == .looking ? 1 : 0.35)

                VStack(alignment: .leading, spacing: 8) {
                    Text("On your Android 13+ phone:").font(.headline)
                    Text("1. Open **Settings → System → Developer options**.")
                    Text("2. Enable **Wireless debugging** and tap Allow.")
                    Text("3. Tap **Pair device with QR code** and scan this code.")
                }
            }

            adbStatusView

            Divider()

            DisclosureGroup("Use 6-digit pairing code instead", isExpanded: $pairing.codeMode) {
                codeEntry.padding(.top, 8)
            }
        }
    }

    @ViewBuilder private var adbStatusView: some View {
        switch pairing.step {
        case .looking:
            line("Waiting for phone to scan Wireless Debugging QR…", busy: true)
        case .pairing(let ip):
            line("Pairing Wireless ADB with \(ip)…", busy: true)
        case .connecting:
            line("Paired! Connecting Wireless ADB…", busy: true)
        case .connected(let name):
            HStack(spacing: 10) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).font(.title2)
                Text("Wireless Mirroring ready for \(name)!")
                    .fontWeight(.medium)
                Spacer()
                Button("Mirror Screen") {
                    PairingWindowController.shared.close()
                    AppState.shared.mirror()
                }
                .keyboardShortcut(.defaultAction)
            }
        case .pairedNotConnected:
            VStack(alignment: .leading, spacing: 8) {
                line("Paired! Enter the IP address & Port shown on your phone’s Wireless debugging screen:", icon: "exclamationmark.triangle.fill")
                HStack {
                    TextField("192.168.1.23:37199", text: $pairing.typedAddress)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 200)
                    Button("Connect") { pairing.connectTyped() }
                }
                problemLine
            }
        case .failed(let message):
            VStack(alignment: .leading, spacing: 8) {
                line(message, icon: "exclamationmark.triangle.fill")
                HStack {
                    Button("Try Again") { pairing.startOver() }
                    if !pairing.details.isEmpty {
                        Button("Show Details") { FriendlyError.showDetails(pairing.details) }
                    }
                }
            }
        case .gaveUp:
            VStack(alignment: .leading, spacing: 8) {
                line("Timed out waiting for Wireless Debugging announcement.", icon: "exclamationmark.triangle.fill")
                Button("Try Again") { pairing.startOver() }
            }
        }
    }

    private var codeEntry: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let screen = pairing.codeScreen {
                Text("Detected phone at \(screen.ip):\(screen.port). Enter 6-digit code:").fontWeight(.medium)
            } else {
                Text("Enter the IP:Port and 6-digit code from “Pair device with pairing code”:")
                    .foregroundStyle(.secondary)
                TextField("192.168.1.23:41443", text: $pairing.typedAddress)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 200)
            }
            HStack {
                TextField("6-digit code", text: $pairing.typedCode)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
                    .frame(width: 130)
                    .onSubmit { pairing.pairWithCode() }
                Button("Pair") { pairing.pairWithCode() }
                    .disabled(!Validation.isPairingCode(pairing.cleanCode) || pairing.step != .looking)
            }
            problemLine
        }
    }

    @ViewBuilder private var problemLine: some View {
        if let problem = pairing.codeProblem {
            Text(problem).foregroundStyle(.orange)
        }
    }

    private func line(_ text: String, busy: Bool = false, icon: String? = nil) -> some View {
        HStack(alignment: .top, spacing: 10) {
            if busy {
                ProgressView().controlSize(.small)
            } else if let icon {
                Image(systemName: icon).foregroundStyle(.orange)
            }
            Text(text)
        }
    }
}
