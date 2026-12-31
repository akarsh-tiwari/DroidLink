import Foundation
import AppKit
import ApplicationServices
import SwiftUI
import CoreGraphics

/// Controls Android media playback from Mac AND handles Presentation Remote commands from Android
/// (Keynote / PowerPoint / Preview slide navigation, black screen toggle, and laser pointer overlay).
@MainActor
public final class MediaAndRemoteModule: ObservableObject, DroidLinkFeatureModule {
    @Published public private(set) var mediaStateByDevice: [String: MediaStatePayload] = [:]
    @Published public private(set) var presentationActive: Bool = false
    @Published public private(set) var activePresentationApp: String = "Desktop"
    @Published public private(set) var laserVisible: Bool = false
    @Published public private(set) var accessibilityWarning: String?

    public let handledTypes: Set<MessageType> = [
        .mediaState,
        .presentationCommand
    ]

    /// Injectable Accessibility check (`AXIsProcessTrusted()`) for unit testing.
    var accessibilityChecker: @MainActor () -> Bool = {
        AXIsProcessTrusted()
    }

    private weak var router: DroidLinkTransportRouter?
    private var laserWindow: NSWindow?

    public init(router: DroidLinkTransportRouter? = nil) {
        self.router = router
    }

    public func attach(router: DroidLinkTransportRouter) {
        self.router = router
    }

    // MARK: - Mac -> Android Media Commands

    public func sendMediaCommand(deviceId: String? = nil, command: String, value: Int64? = nil) {
        Task {
            try? await router?.send(
                type: .mediaCommand,
                payload: MediaCommandPayload(command: command, value: value),
                toDeviceId: deviceId
            )
        }
    }

    public func togglePlayPause(deviceId: String? = nil) {
        sendMediaCommand(deviceId: deviceId, command: "play_pause")
    }

    public func nextTrack(deviceId: String? = nil) {
        sendMediaCommand(deviceId: deviceId, command: "next")
    }

    public func previousTrack(deviceId: String? = nil) {
        sendMediaCommand(deviceId: deviceId, command: "previous")
    }

    public func setVolume(deviceId: String? = nil, percent: Int) {
        let clamped = max(0, min(100, percent))
        sendMediaCommand(deviceId: deviceId, command: "volume_set", value: Int64(clamped))
    }

    public func seek(deviceId: String? = nil, positionMs: Int64) {
        sendMediaCommand(deviceId: deviceId, command: "seek", value: max(0, positionMs))
    }

    // MARK: - DroidLinkFeatureModule

    public func handle(envelope: RawWireEnvelope) async {
        switch envelope.type {
        case .mediaState:
            guard let state = try? envelope.decodePayload(MediaStatePayload.self) else { return }
            mediaStateByDevice[envelope.deviceId] = state

        case .presentationCommand:
            guard let cmd = try? envelope.decodePayload(PresentationCommandPayload.self) else { return }
            executePresentationCommand(cmd, requesterDeviceId: envelope.deviceId)

        default:
            break
        }
    }

    // MARK: - Presentation Remote Execution via CGEvent

    private func executePresentationCommand(_ cmd: PresentationCommandPayload, requesterDeviceId: String) {
        let frontApp = NSWorkspace.shared.frontmostApplication
        let appName = frontApp?.localizedName ?? "Desktop"
        let bundleId = frontApp?.bundleIdentifier ?? ""
        activePresentationApp = appName

        let requiresAccessibility: Bool
        switch cmd.action {
        case "next_slide", "prev_slide", "blank_screen", "start_show", "end_show":
            requiresAccessibility = true
        default:
            requiresAccessibility = false
        }

        if requiresAccessibility && !accessibilityChecker() {
            let warning = "Grant Accessibility permission in System Settings → Privacy & Security → Accessibility so Android can control presentations."
            accessibilityWarning = warning
            if cmd.action == "end_show" {
                hideLaserPointer()
                presentationActive = false
            }
            Task {
                try? await router?.send(
                    type: .presentationState,
                    payload: PresentationStatePayload(
                        active: false,
                        appName: appName,
                        slideIndex: nil,
                        totalSlides: nil,
                        speakerNotes: warning
                    ),
                    toDeviceId: requesterDeviceId
                )
            }
            return
        }

        if requiresAccessibility {
            accessibilityWarning = nil
        }

        switch cmd.action {
        case "next_slide":
            postKeyPress(keyCode: 0x7C) // Right Arrow
            presentationActive = true

        case "prev_slide":
            postKeyPress(keyCode: 0x7B) // Left Arrow
            presentationActive = true

        case "blank_screen":
            postKeyPress(keyCode: 0x0B) // 'B' toggles black screen in Keynote & PowerPoint

        case "start_show":
            if bundleId.contains("iWork.Keynote") {
                postKeyPress(keyCode: 0x23, flags: [.maskCommand, .maskAlternate]) // Cmd+Opt+P
            } else if bundleId.contains("microsoft.Powerpoint") {
                postKeyPress(keyCode: 0x24, flags: [.maskCommand, .maskShift]) // Cmd+Shift+Return
            } else {
                postKeyPress(keyCode: 0x03, flags: [.maskCommand, .maskControl]) // Fullscreen shortcut
            }
            presentationActive = true

        case "end_show":
            postKeyPress(keyCode: 0x35) // Escape
            hideLaserPointer()
            presentationActive = false

        case "laser_move":
            if let nx = cmd.normX, let ny = cmd.normY {
                showLaserPointer(normX: nx, normY: ny)
            }

        case "laser_hide":
            hideLaserPointer()

        default:
            break
        }

        Task {
            try? await router?.send(
                type: .presentationState,
                payload: PresentationStatePayload(
                    active: presentationActive,
                    appName: appName,
                    slideIndex: nil,
                    totalSlides: nil,
                    speakerNotes: nil
                ),
                toDeviceId: requesterDeviceId
            )
        }
    }

    private func postKeyPress(keyCode: CGKeyCode, flags: CGEventFlags = []) {
        guard let source = CGEventSource(stateID: .hidSystemState) else { return }
        let keyDown = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true)
        keyDown?.flags = flags
        let keyUp = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false)
        keyUp?.flags = flags
        keyDown?.post(tap: .cghidEventTap)
        keyUp?.post(tap: .cghidEventTap)
    }

    // MARK: - Virtual Laser Pointer Overlay

    private func showLaserPointer(normX: Double, normY: Double) {
        guard let screen = NSScreen.main else { return }
        let clampedX = max(0.0, min(1.0, normX))
        let clampedY = max(0.0, min(1.0, normY))
        let dotSize: CGFloat = 24
        let frame = screen.frame
        let x = frame.minX + CGFloat(clampedX) * frame.width - dotSize / 2
        let y = frame.minY + CGFloat(1.0 - clampedY) * frame.height - dotSize / 2

        if laserWindow == nil {
            let win = NSWindow(
                contentRect: NSRect(x: x, y: y, width: dotSize, height: dotSize),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            win.isOpaque = false
            win.backgroundColor = .clear
            win.ignoresMouseEvents = true
            win.level = .screenSaver
            win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

            let view = NSView(frame: NSRect(x: 0, y: 0, width: dotSize, height: dotSize))
            view.wantsLayer = true
            view.layer?.backgroundColor = NSColor.systemRed.withAlphaComponent(0.9).cgColor
            view.layer?.cornerRadius = dotSize / 2
            view.layer?.shadowColor = NSColor.systemRed.cgColor
            view.layer?.shadowRadius = 8
            view.layer?.shadowOpacity = 1.0
            view.layer?.shadowOffset = .zero
            win.contentView = view
            laserWindow = win
        }

        laserWindow?.setFrameOrigin(NSPoint(x: x, y: y))
        laserWindow?.orderFrontRegardless()
        laserVisible = true
    }

    private func hideLaserPointer() {
        laserWindow?.orderOut(nil)
        laserVisible = false
    }
}

// MARK: - SwiftUI Media Control Card

public struct MediaControlCardView: View {
    @ObservedObject private var module: MediaAndRemoteModule
    private let deviceId: String
    @State private var sliderVolume: Double = 50

    public init(module: MediaAndRemoteModule, deviceId: String) {
        self.module = module
        self.deviceId = deviceId
    }

    private var state: MediaStatePayload? {
        module.mediaStateByDevice[deviceId]
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                if let b64 = state?.artworkBase64,
                   let data = Data(base64Encoded: b64),
                   let img = NSImage(data: data) {
                    Image(nsImage: img)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 56, height: 56)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                } else {
                    RoundedRectangle(cornerRadius: 10)
                        .fill(Color.accentColor.opacity(0.15))
                        .frame(width: 56, height: 56)
                        .overlay(Image(systemName: "music.note").font(.title2))
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(state?.title.isEmpty == false ? state!.title : "Nothing Playing")
                        .font(.headline)
                        .lineLimit(1)
                    Text(state?.artist.isEmpty == false ? state!.artist : "Android Media")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if let app = state?.appName, !app.isEmpty {
                        Text(app)
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
                Spacer()
            }

            HStack(spacing: 18) {
                Spacer()
                Button {
                    module.previousTrack(deviceId: deviceId)
                } label: {
                    Image(systemName: "backward.fill").font(.title3)
                }
                .buttonStyle(.plain)

                Button {
                    module.togglePlayPause(deviceId: deviceId)
                } label: {
                    Image(systemName: state?.isPlaying == true ? "pause.circle.fill" : "play.circle.fill")
                        .font(.largeTitle)
                }
                .buttonStyle(.plain)

                Button {
                    module.nextTrack(deviceId: deviceId)
                } label: {
                    Image(systemName: "forward.fill").font(.title3)
                }
                .buttonStyle(.plain)
                Spacer()
            }

            HStack(spacing: 8) {
                Image(systemName: "speaker.fill").foregroundStyle(.secondary)
                Slider(value: $sliderVolume, in: 0...100, step: 1) { editing in
                    if !editing {
                        module.setVolume(deviceId: deviceId, percent: Int(sliderVolume))
                    }
                }
                Image(systemName: "speaker.wave.3.fill").foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color(nsColor: .controlBackgroundColor)))
        .onChange(of: state?.volumePercent) { _, newVal in
            if let v = newVal { sliderVolume = Double(v) }
        }
    }
}
