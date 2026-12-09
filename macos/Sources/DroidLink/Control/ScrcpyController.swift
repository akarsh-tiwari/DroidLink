import Foundation
import SwiftUI

public enum ScrcpyTransportMode: String, CaseIterable, Identifiable, Sendable {
    case usb = "USB"
    case wifi = "Wi-Fi"
    public var id: String { rawValue }
}

public struct ScrcpyOptions: Equatable, Sendable {
    public var maxFps: Int = 60
    public var maxSize: Int = 1920
    public var videoBitRateMbps: Int = 12
    public var forwardAudio: Bool = true
    public var pocketModeScreenOff: Bool = false
    public var stayAwake: Bool = true
    public var useUhidInput: Bool = true
    public var transport: ScrcpyTransportMode = .usb
    public var wifiIpAddress: String = ""
    public var adbTcpPort: Int = 5555

    public init() {}
}

/// Apple Silicon `scrcpy` controller supporting 60fps mirroring, audio forwarding,
/// keyboard/mouse HID control, Pocket Mode (screen off), and 1-click USB <-> Wi-Fi switch.
@MainActor
public final class ScrcpyController: ObservableObject {
    @Published public var options = ScrcpyOptions()
    @Published public private(set) var isRunning: Bool = false
    @Published public private(set) var statusMessage: String = "Idle"
    @Published public private(set) var recentLogs: [String] = []
    @Published public private(set) var scrcpyBinaryPath: String?
    @Published public private(set) var adbBinaryPath: String?

    private var activeProcess: Process?

    public init() {
        scrcpyBinaryPath = Self.locateBinary(named: "scrcpy")
        adbBinaryPath = Self.locateBinary(named: "adb")
    }

    public func startMirroring(deviceSerial: String? = nil, deviceDisplayName: String = "DroidLink Mirror") {
        guard !isRunning else { return }
        guard let scrcpyPath = scrcpyBinaryPath ?? Self.locateBinary(named: "scrcpy") else {
            statusMessage = "scrcpy not found. Install via: brew install scrcpy"
            return
        }
        scrcpyBinaryPath = scrcpyPath

        Task {
            var resolvedSerial = deviceSerial
            if options.transport == .wifi {
                let ip = options.wifiIpAddress.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !ip.isEmpty else {
                    statusMessage = "Enter Android Wi-Fi IP address first"
                    return
                }
                let target = "\(ip):\(options.adbTcpPort)"
                statusMessage = "Connecting ADB over Wi-Fi (\(target))…"
                _ = await runAdb(arguments: ["connect", target])
                resolvedSerial = target
            }

            launchScrcpyProcess(
                binaryPath: scrcpyPath,
                serial: resolvedSerial,
                windowTitle: deviceDisplayName
            )
        }
    }

    public func stopMirroring() {
        guard let proc = activeProcess else { return }
        if proc.isRunning {
            proc.terminate()
        }
        activeProcess = nil
        isRunning = false
        statusMessage = "Stopped"
    }

    /// Switches a USB-connected phone into wireless `adb tcpip 5555` mode and connects over Wi-Fi.
    public func switchUsbToWifi(wifiIp: String) {
        let ip = wifiIp.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !ip.isEmpty else {
            statusMessage = "Wi-Fi IP required for wireless switch"
            return
        }
        options.wifiIpAddress = ip
        Task {
            statusMessage = "Enabling ADB TCP/IP on port \(options.adbTcpPort)…"
            _ = await runAdb(arguments: ["tcpip", "\(options.adbTcpPort)"])
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            let target = "\(ip):\(options.adbTcpPort)"
            let out = await runAdb(arguments: ["connect", target])
            options.transport = .wifi
            statusMessage = out.isEmpty ? "Wi-Fi ADB ready (\(target))" : out.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    private func launchScrcpyProcess(binaryPath: String, serial: String?, windowTitle: String) {
        var args: [String] = [
            "--window-title", windowTitle,
            "--max-fps", "\(options.maxFps)",
            "--max-size", "\(options.maxSize)",
            "--video-bit-rate", "\(options.videoBitRateMbps)M",
            "--video-codec", "h264"
        ]

        if let serial, !serial.isEmpty {
            args.append(contentsOf: ["--serial", serial])
        } else if options.transport == .usb {
            args.append("--select-usb")
        } else {
            args.append("--select-tcpip")
        }

        if options.forwardAudio {
            args.append(contentsOf: ["--audio-codec", "opus"])
        } else {
            args.append("--no-audio")
        }

        if options.pocketModeScreenOff {
            args.append("--turn-screen-off")
        }

        if options.stayAwake {
            args.append("--stay-awake")
        }

        if options.useUhidInput {
            args.append(contentsOf: ["--keyboard=uhid", "--mouse=uhid"])
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: binaryPath)
        process.arguments = args

        var env = ProcessInfo.processInfo.environment
        let extraPath = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        env["PATH"] = extraPath + ":" + (env["PATH"] ?? "")
        if let adb = adbBinaryPath {
            env["ADB"] = adb
        }
        process.environment = env

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe

        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty, let line = String(data: data, encoding: .utf8) else { return }
            Task { @MainActor [weak self] in
                self?.appendLog(line)
            }
        }

        process.terminationHandler = { [weak self] proc in
            pipe.fileHandleForReading.readabilityHandler = nil
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isRunning = false
                self.activeProcess = nil
                self.statusMessage = proc.terminationStatus == 0 ? "Mirroring ended" : "Exited (code \(proc.terminationStatus))"
            }
        }

        do {
            try process.run()
            activeProcess = process
            isRunning = true
            statusMessage = "Mirroring (\(options.transport.rawValue) • \(options.maxFps)fps)"
        } catch {
            statusMessage = "Failed to launch scrcpy: \(error.localizedDescription)"
        }
    }

    private func runAdb(arguments: [String]) async -> String {
        guard let adbPath = adbBinaryPath ?? Self.locateBinary(named: "adb") else {
            return "adb not found"
        }
        adbBinaryPath = adbPath

        return await Task.detached(priority: .userInitiated) {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: adbPath)
            proc.arguments = arguments
            let pipe = Pipe()
            proc.standardOutput = pipe
            proc.standardError = pipe
            do {
                try proc.run()
                proc.waitUntilExit()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                return String(data: data, encoding: .utf8) ?? ""
            } catch {
                return error.localizedDescription
            }
        }.value
    }

    private func appendLog(_ text: String) {
        let lines = text.split(separator: "\n").map(String.init)
        recentLogs.append(contentsOf: lines)
        if recentLogs.count > 80 {
            recentLogs.removeFirst(recentLogs.count - 80)
        }
    }

    private static func locateBinary(named name: String) -> String? {
        let candidates = [
            "/opt/homebrew/bin/\(name)",
            "/usr/local/bin/\(name)",
            Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/bin/\(name)").path
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }
}

public struct ScrcpyControlView: View {
    @ObservedObject private var controller: ScrcpyController
    private let defaultWifiIp: String

    public init(controller: ScrcpyController, defaultWifiIp: String = "") {
        self.controller = controller
        self.defaultWifiIp = defaultWifiIp
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Screen Mirroring (scrcpy)", systemImage: "iphone.and.arrow.forward")
                    .font(.headline)
                Spacer()
                Text(controller.statusMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Picker("Transport", selection: $controller.options.transport) {
                ForEach(ScrcpyTransportMode.allCases) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)

            if controller.options.transport == .wifi {
                HStack(spacing: 8) {
                    TextField("Phone IP (e.g. 192.168.1.42)", text: $controller.options.wifiIpAddress)
                        .textFieldStyle(.roundedBorder)
                    Button("USB -> Wi-Fi") {
                        controller.switchUsbToWifi(wifiIp: controller.options.wifiIpAddress)
                    }
                    .buttonStyle(.bordered)
                }
            }

            HStack(spacing: 16) {
                Toggle("Forward Audio", isOn: $controller.options.forwardAudio)
                Toggle("Pocket Mode (Screen Off)", isOn: $controller.options.pocketModeScreenOff)
                Toggle("60 FPS", isOn: Binding(
                    get: { controller.options.maxFps >= 60 },
                    set: { controller.options.maxFps = $0 ? 60 : 30 }
                ))
            }

            HStack(spacing: 10) {
                if controller.isRunning {
                    Button("Stop Mirroring", role: .destructive) {
                        controller.stopMirroring()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                } else {
                    Button("Start Mirroring") {
                        controller.startMirroring()
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color(nsColor: .controlBackgroundColor)))
        .onAppear {
            if controller.options.wifiIpAddress.isEmpty && !defaultWifiIp.isEmpty {
                controller.options.wifiIpAddress = defaultWifiIp
            }
        }
    }
}
