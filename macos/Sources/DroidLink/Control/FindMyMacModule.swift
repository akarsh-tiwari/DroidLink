import Foundation
import AppKit
import SwiftUI

public struct SystemAudioSnapshot: Equatable, Sendable {
    public let volumePercent: Int
    public let isMuted: Bool

    public init(volumePercent: Int, isMuted: Bool) {
        self.volumePercent = max(0, min(100, volumePercent))
        self.isMuted = isMuted
    }
}

/// Injectable abstraction for reading and overriding macOS system output volume & mute state
/// so unit tests can verify exact save/override/restore behavior without mutating host speakers.
public protocol SystemAudioVolumeControlling: AnyObject, Sendable {
    func readCurrentAudioState() -> SystemAudioSnapshot
    func applyAudioState(volumePercent: Int, muted: Bool)
}

public final class AppleScriptSystemAudioController: SystemAudioVolumeControlling, @unchecked Sendable {
    public init() {}

    public func readCurrentAudioState() -> SystemAudioSnapshot {
        let output = runOsaScript("output volume of (get volume settings) & \",\" & output muted of (get volume settings)")
        let parts = output.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ",")
        let vol = parts.first.flatMap { Int($0.trimmingCharacters(in: .whitespaces)) } ?? 50
        let muted = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces).lowercased() == "true" : false
        return SystemAudioSnapshot(volumePercent: vol, isMuted: muted)
    }

    public func applyAudioState(volumePercent: Int, muted: Bool) {
        let clamped = max(0, min(100, volumePercent))
        let script = muted
            ? "set volume with output muted"
            : "set volume output volume \(clamped) without output muted"
        _ = runOsaScript(script)
    }

    private func runOsaScript(_ script: String) -> String {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        proc.arguments = ["-e", script]
        let outPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = Pipe()
        do {
            try proc.run()
            proc.waitUntilExit()
            let data = outPipe.fileHandleForReading.readDataToEndOfFile()
            return String(data: data, encoding: .utf8) ?? ""
        } catch {
            return ""
        }
    }
}

/// Handles Android "Ring My Mac" (`find_mac_ring` / `find_mac_stop`):
/// saves current macOS volume & mute state, temporarily overrides mute/low volume,
/// plays a loud looping chime, displays a full-screen "Found It / Stop" overlay,
/// and restores the exact previous volume & mute state upon dismissal.
@MainActor
public final class FindMyMacModule: ObservableObject, DroidLinkFeatureModule {
    @Published public private(set) var isRinging: Bool = false
    @Published public private(set) var ringMessage: String = "Find My Mac triggered from Android"
    @Published public private(set) var savedAudioSnapshot: SystemAudioSnapshot?

    public let handledTypes: Set<MessageType> = [
        .findMacRing,
        .findMacStop
    ]

    private weak var router: DroidLinkTransportRouter?
    private let audioController: SystemAudioVolumeControlling
    private let enableUIAndSound: Bool
    private var chimeTask: Task<Void, Never>?
    private var autoStopTask: Task<Void, Never>?
    private var overlayWindows: [NSWindow] = []
    private var activeSourceDeviceId: String?

    public init(
        router: DroidLinkTransportRouter? = nil,
        audioController: SystemAudioVolumeControlling = AppleScriptSystemAudioController(),
        enableUIAndSound: Bool? = nil
    ) {
        self.router = router
        self.audioController = audioController
        self.enableUIAndSound = enableUIAndSound ?? (Bundle.main.bundleURL.pathExtension == "app")
    }

    public func attach(router: DroidLinkTransportRouter) {
        self.router = router
    }

    public func handle(envelope: RawWireEnvelope) async {
        switch envelope.type {
        case .findMacRing:
            guard let req = try? envelope.decodePayload(FindMacRingPayload.self) else { return }
            startRinging(fromDeviceId: envelope.deviceId, payload: req)

        case .findMacStop:
            stopRinging(notifyDeviceId: nil, reason: "remote_stop")

        default:
            break
        }
    }

    public func startRinging(fromDeviceId deviceId: String?, payload: FindMacRingPayload) {
        activeSourceDeviceId = deviceId
        ringMessage = payload.message?.isEmpty == false ? payload.message! : "Your Android device is locating this Mac"

        if savedAudioSnapshot == nil {
            savedAudioSnapshot = audioController.readCurrentAudioState()
        }

        if payload.overrideMute {
            let currentVol = savedAudioSnapshot?.volumePercent ?? 50
            audioController.applyAudioState(volumePercent: max(85, currentVol), muted: false)
        }

        isRinging = true

        if enableUIAndSound {
            showFullScreenOverlay()
            startChimeLoop()
        }

        autoStopTask?.cancel()
        let durationNs = UInt64(max(5, min(180, payload.durationSeconds))) * 1_000_000_000
        autoStopTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: durationNs)
            guard !Task.isCancelled else { return }
            self?.stopRinging(notifyDeviceId: deviceId, reason: "timeout")
        }

        Task {
            try? await router?.send(
                type: .findMacAck,
                payload: FindMacAckPayload(
                    ringing: true,
                    previousVolumePercent: savedAudioSnapshot?.volumePercent,
                    wasMuted: savedAudioSnapshot?.isMuted
                ),
                toDeviceId: deviceId
            )
        }
    }

    public func stopRinging(notifyDeviceId: String? = nil, reason: String = "found_on_mac") {
        let targetDevice = notifyDeviceId ?? activeSourceDeviceId
        autoStopTask?.cancel()
        autoStopTask = nil
        chimeTask?.cancel()
        chimeTask = nil

        if let saved = savedAudioSnapshot {
            audioController.applyAudioState(volumePercent: saved.volumePercent, muted: saved.isMuted)
            savedAudioSnapshot = nil
        }

        dismissOverlayWindows()
        isRinging = false
        activeSourceDeviceId = nil

        Task {
            try? await router?.send(
                type: .findMacAck,
                payload: FindMacAckPayload(ringing: false, previousVolumePercent: nil, wasMuted: nil),
                toDeviceId: targetDevice
            )
            if reason == "found_on_mac" {
                try? await router?.send(
                    type: .findMacStop,
                    payload: FindMacStopPayload(reason: reason),
                    toDeviceId: targetDevice
                )
            }
        }
    }

    // MARK: - Chime Loop & Full-Screen Overlay

    private func startChimeLoop() {
        chimeTask?.cancel()
        chimeTask = Task { [weak self] in
            while !Task.isCancelled {
                await MainActor.run {
                    if let sound = NSSound(named: NSSound.Name("Sosumi"))
                        ?? NSSound(named: NSSound.Name("Glass"))
                        ?? NSSound(named: NSSound.Name("Ping")) {
                        sound.play()
                    } else {
                        NSSound.beep()
                    }
                }
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                guard self != nil else { break }
            }
        }
    }

    private func showFullScreenOverlay() {
        dismissOverlayWindows()
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return }

        for screen in screens {
            let window = NSWindow(
                contentRect: screen.frame,
                styleMask: [.borderless],
                backing: .buffered,
                defer: false,
                screen: screen
            )
            window.level = .screenSaver
            window.isOpaque = false
            window.backgroundColor = NSColor.black.withAlphaComponent(0.78)
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            window.contentView = NSHostingView(
                rootView: FindMyMacOverlayView(
                    message: ringMessage,
                    onFoundStop: { [weak self] in
                        self?.stopRinging(reason: "found_on_mac")
                    }
                )
            )
            window.makeKeyAndOrderFront(nil)
            overlayWindows.append(window)
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    private func dismissOverlayWindows() {
        for win in overlayWindows {
            win.orderOut(nil)
            win.close()
        }
        overlayWindows.removeAll()
    }
}

private struct FindMyMacOverlayView: View {
    let message: String
    let onFoundStop: () -> Void
    @State private var pulsing = false

    var body: some View {
        ZStack {
            Color.black.opacity(0.65).ignoresSafeArea()

            VStack(spacing: 24) {
                ZStack {
                    Circle()
                        .stroke(Color.blue.opacity(0.45), lineWidth: 6)
                        .frame(width: pulsing ? 200 : 120, height: pulsing ? 200 : 120)
                        .opacity(pulsing ? 0.0 : 0.9)
                        .animation(.easeOut(duration: 1.2).repeatForever(autoreverses: false), value: pulsing)

                    Image(systemName: "bell.and.waves.left.and.right.fill")
                        .font(.system(size: 64))
                        .foregroundStyle(.white)
                        .padding(32)
                        .background(Circle().fill(Color.blue))
                }

                Text("Find My Mac")
                    .font(.system(size: 38, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)

                Text(message)
                    .font(.title3)
                    .foregroundStyle(.white.opacity(0.85))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 480)

                Button(action: onFoundStop) {
                    Label("Found It / Stop", systemImage: "checkmark.circle.fill")
                        .font(.title2.bold())
                        .padding(.horizontal, 36)
                        .padding(.vertical, 16)
                }
                .buttonStyle(.borderedProminent)
                .tint(.green)
                .keyboardShortcut(.escape, modifiers: [])
            }
            .padding(40)
            .background(
                RoundedRectangle(cornerRadius: 28)
                    .fill(.ultraThinMaterial)
            )
        }
        .onAppear { pulsing = true }
    }
}
