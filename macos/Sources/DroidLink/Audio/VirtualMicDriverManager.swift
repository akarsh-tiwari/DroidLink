import AppKit
import CoreAudio
import Foundation
import SwiftUI

public enum VirtualMicDriverStatus: Equatable, Sendable {
    case notInstalled
    case installedPendingReload
    case active
    case installing
    case failed(String)

    public var displayTitle: String {
        switch self {
        case .notInstalled: return "Not Installed"
        case .installedPendingReload: return "Restarting Audio…"
        case .active: return "Active in macOS Sound"
        case .installing: return "Installing…"
        case .failed: return "Install Failed"
        }
    }
}

/// Manages installation, CoreAudio registration verification, and lifecycle of the native
/// `DroidLinkAudio.driver` HAL plug-in (zero BlackHole dependency, #10).
@MainActor
public final class VirtualMicDriverManager: ObservableObject {
    nonisolated public static let driverBundleName = "DroidLinkAudio.driver"
    nonisolated public static let installDestinationPath = "/Library/Audio/Plug-Ins/HAL/DroidLinkAudio.driver"
    nonisolated public static let expectedDeviceUID = "com.droidlink.audio.virtualmic.device"
    nonisolated public static let expectedDeviceName = "DroidLink Virtual Mic"

    @Published public private(set) var status: VirtualMicDriverStatus = .notInstalled
    @Published public private(set) var driverBundlePresentOnDisk: Bool = false
    @Published public private(set) var coreAudioDeviceRegistered: Bool = false
    @Published public private(set) var statusDetail: String = "Install the native DroidLink Virtual Mic driver — no BlackHole required."

    private weak var router: DroidLinkTransportRouter?

    public init(router: DroidLinkTransportRouter? = nil) {
        self.router = router
        refreshStatus()
    }

    public func attach(router: DroidLinkTransportRouter) {
        self.router = router
    }

    /// Checks both `/Library/Audio/Plug-Ins/HAL/DroidLinkAudio.driver` and CoreAudio HAL live device list.
    @discardableResult
    public func refreshStatus() -> VirtualMicDriverStatus {
        let onDisk = FileManager.default.fileExists(atPath: Self.installDestinationPath)
        let registered = Self.isVirtualMicRegisteredInCoreAudio()

        driverBundlePresentOnDisk = onDisk
        coreAudioDeviceRegistered = registered

        if onDisk && registered {
            status = .active
            statusDetail = "\"\(Self.expectedDeviceName)\" is live in macOS Sound Input & all conferencing apps (Zoom, Meet, Discord, Teams)."
        } else if onDisk && !registered {
            status = .installedPendingReload
            statusDetail = "Driver bundle is installed. Click Re-register Audio Daemon to refresh coreaudiod."
        } else {
            status = .notInstalled
            statusDetail = "One-click native CoreAudio HAL driver — streams Android mic directly into macOS without BlackHole."
        }
        return status
    }

    public func broadcastStatus(isStreamingAudio: Bool, toDeviceId: String? = nil) {
        let installed = driverBundlePresentOnDisk
        let registered = coreAudioDeviceRegistered
        Task {
            try? await router?.send(
                type: .virtualMicStatus,
                payload: VirtualMicStatusPayload(
                    driverInstalled: installed,
                    coreAudioRegistered: registered,
                    deviceName: Self.expectedDeviceName,
                    isStreamingAudio: isStreamingAudio,
                    sampleRateHz: Int(SharedMicRingBuffer.sampleRate)
                ),
                toDeviceId: toDeviceId
            )
        }
    }

    /// Locates the bundled `DroidLinkAudio.driver` inside `DroidLink.app/Contents/Library/Audio/`.
    public func locateBundledDriverPath() -> String? {
        let candidates = [
            Bundle.main.bundleURL
                .appendingPathComponent("Contents/Library/Audio/\(Self.driverBundleName)").path,
            Bundle.main.resourceURL?
                .appendingPathComponent("Audio/\(Self.driverBundleName)").path
        ].compactMap { $0 }

        return candidates.first { FileManager.default.fileExists(atPath: $0) }
    }

    /// One-click authorized installer: copies `DroidLinkAudio.driver` into `/Library/Audio/Plug-Ins/HAL/`
    /// and restarts `coreaudiod` via macOS Administrator Privileges prompt.
    ///
    /// Security: validates that the bundled driver resides inside `Bundle.main.bundleURL` and
    /// never interpolates untrusted user input into the privileged command.
    public func installDriver() {
        guard let sourcePath = locateBundledDriverPath() else {
            status = .failed("Bundled DroidLinkAudio.driver not found. Run macos/build.sh to package DroidLink.app.")
            statusDetail = "Run ./build.sh in macos/ to compile and embed DroidLinkAudio.driver inside DroidLink.app."
            return
        }

        // Strict path validation: source must be inside our own app bundle and contain no shell metacharacters.
        let resolvedSource = URL(fileURLWithPath: sourcePath).standardizedFileURL.path
        let appRoot = Bundle.main.bundleURL.standardizedFileURL.path
        guard resolvedSource.hasPrefix(appRoot),
              resolvedSource.rangeOfCharacter(from: CharacterSet(charactersIn: "'\"$;`\\|&<>\n\r")) == nil else {
            status = .failed("Driver bundle path failed safety validation.")
            statusDetail = "Move DroidLink.app to /Applications before installing the virtual microphone driver."
            return
        }

        status = .installing
        statusDetail = "Waiting for macOS administrator authorization…"

        let shellCmd = [
            "/bin/mkdir -p '/Library/Audio/Plug-Ins/HAL'",
            "/bin/rm -rf '/Library/Audio/Plug-Ins/HAL/DroidLinkAudio.driver'",
            "/usr/bin/ditto '\(resolvedSource)' '/Library/Audio/Plug-Ins/HAL/DroidLinkAudio.driver'",
            "/usr/sbin/chown -R root:wheel '/Library/Audio/Plug-Ins/HAL/DroidLinkAudio.driver'",
            "/bin/chmod -R 755 '/Library/Audio/Plug-Ins/HAL/DroidLinkAudio.driver'",
            "/bin/launchctl kickstart -kp system/com.apple.audio.coreaudiod || /usr/bin/killall -9 coreaudiod"
        ].joined(separator: " && ")

        runPrivilegedInstallScript(shellCommand: shellCmd)
    }

    /// Removes `/Library/Audio/Plug-Ins/HAL/DroidLinkAudio.driver` and restarts `coreaudiod`.
    public func uninstallDriver() {
        status = .installing
        statusDetail = "Removing DroidLink Virtual Mic driver…"
        let shellCmd = [
            "/bin/rm -rf '/Library/Audio/Plug-Ins/HAL/DroidLinkAudio.driver'",
            "/bin/launchctl kickstart -kp system/com.apple.audio.coreaudiod || /usr/bin/killall -9 coreaudiod"
        ].joined(separator: " && ")
        runPrivilegedInstallScript(shellCommand: shellCmd)
    }

    /// Restarts `coreaudiod` when driver is already copied to `/Library/Audio/Plug-Ins/HAL`.
    public func restartCoreAudioDaemon() {
        status = .installing
        statusDetail = "Restarting macOS CoreAudio daemon…"
        let shellCmd = "/bin/launchctl kickstart -kp system/com.apple.audio.coreaudiod || /usr/bin/killall -9 coreaudiod"
        runPrivilegedInstallScript(shellCommand: shellCmd)
    }

    private func runPrivilegedInstallScript(shellCommand: String) {
        Task.detached(priority: .userInitiated) {
            let escaped = shellCommand.replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
            let appleScriptSource = "do shell script \"\(escaped)\" with administrator privileges"
            var errorInfo: NSDictionary?
            let script = NSAppleScript(source: appleScriptSource)
            _ = script?.executeAndReturnError(&errorInfo)

            if let err = errorInfo {
                let msg = (err[NSAppleScript.errorMessage] as? String) ?? "Authorization canceled or failed."
                await MainActor.run {
                    self.status = .failed(msg)
                    self.statusDetail = msg
                }
                return
            }

            // Allow coreaudiod ~1.5s to reload HAL plug-ins before checking device registration.
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            await MainActor.run {
                self.refreshStatus()
                self.broadcastStatus(isStreamingAudio: false)
            }
        }
    }

    /// Queries CoreAudio HAL directly for `"DroidLink Virtual Mic"` (`com.droidlink.audio.virtualmic.device`).
    public nonisolated static func isVirtualMicRegisteredInCoreAudio() -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &dataSize
        ) == noErr, dataSize > 0 else {
            return false
        }

        let deviceCount = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        var devices = [AudioDeviceID](repeating: 0, count: deviceCount)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &dataSize,
            &devices
        ) == noErr else {
            return false
        }

        for devId in devices {
            if let uid = readStringProperty(deviceId: devId, selector: kAudioDevicePropertyDeviceUID),
               uid == expectedDeviceUID {
                return true
            }
            if let name = readStringProperty(deviceId: devId, selector: kAudioDevicePropertyDeviceNameCFString),
               name == expectedDeviceName {
                return true
            }
        }
        return false
    }

    private nonisolated static func readStringProperty(deviceId: AudioDeviceID, selector: AudioObjectPropertySelector) -> String? {
        var addr = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var cfStr: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = AudioObjectGetPropertyData(deviceId, &addr, 0, nil, &size, &cfStr)
        guard status == noErr, let str = cfStr?.takeRetainedValue() else { return nil }
        return str as String
    }
}

// MARK: - SwiftUI One-Click Virtual Mic Driver Card

public struct VirtualMicDriverCardView: View {
    @ObservedObject var manager: VirtualMicDriverManager
    let isStreamingAudio: Bool

    public init(manager: VirtualMicDriverManager, isStreamingAudio: Bool = false) {
        self.manager = manager
        self.isStreamingAudio = isStreamingAudio
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Native Virtual Microphone (CoreAudio HAL)", systemImage: "mic.badge.plus")
                    .font(.headline)
                Spacer()
                Text(manager.status.displayTitle)
                    .font(.caption.bold())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(badgeColor.opacity(0.18)))
                    .foregroundStyle(badgeColor)
            }

            Text(manager.statusDetail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 10) {
                if isStreamingAudio {
                    Label("Feeding DroidLink Virtual Mic (48 kHz)", systemImage: "waveform")
                        .font(.caption.bold())
                        .foregroundStyle(.green)
                }
                Spacer()
                Button("Refresh") {
                    manager.refreshStatus()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                switch manager.status {
                case .active:
                    Button("Uninstall Driver", role: .destructive) {
                        manager.uninstallDriver()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                case .installedPendingReload:
                    Button("Restart CoreAudio") {
                        manager.restartCoreAudioDaemon()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                case .installing:
                    ProgressView().controlSize(.small)
                case .notInstalled, .failed:
                    Button("Install Virtual Mic Driver") {
                        manager.installDriver()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color(nsColor: .controlBackgroundColor)))
        .onAppear { manager.refreshStatus() }
    }

    private var badgeColor: Color {
        switch manager.status {
        case .active: return .green
        case .installedPendingReload, .installing: return .orange
        case .failed: return .red
        case .notInstalled: return .secondary
        }
    }
}
