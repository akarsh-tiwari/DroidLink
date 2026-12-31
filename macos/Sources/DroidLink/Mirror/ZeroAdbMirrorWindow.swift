import AVFoundation
import AppKit
import DroidLinkCore
import SwiftUI
import UniformTypeIdentifiers

public enum MirrorScaleMode: String, CaseIterable, Sendable {
    case fit = "Fit"
    case fill = "Fill"
    case nativeOneToOne = "1:1"

    var next: MirrorScaleMode {
        switch self {
        case .fit: return .fill
        case .fill: return .nativeOneToOne
        case .nativeOneToOne: return .fit
        }
    }

    var videoGravity: AVLayerVideoGravity {
        switch self {
        case .fit: return .resizeAspect
        case .fill: return .resizeAspectFill
        case .nativeOneToOne: return .resizeAspect
        }
    }
}

/// Native macOS Zero-ADB Pro Phone Mirroring Window with:
/// - Zero-copy Metal-backed `AVSampleBufferDisplayLayer` (60/120 Hz ProMotion VSync)
/// - Android 10+ Internal Audio Sync with mute/toggle
/// - Fit / Fill / 1:1 scaling & manual 90° rotation + automatic portrait/landscape sizing
/// - Finder/Desktop → Android Drag-and-Drop over mTLS 1.3 + Android → Mac Drag-Out chip
@MainActor
public final class ZeroAdbMirrorWindowController {
    public static let shared = ZeroAdbMirrorWindowController()
    private var window: NSWindow?

    public func show(
        receiver: ZeroAdbMirrorReceiver,
        deviceName: String,
        onSwitchToScrcpy: (() -> Void)? = nil,
        onDropFiles: (([URL]) -> Void)? = nil,
        onDragOutFileURL: (() -> URL?)? = nil
    ) {
        let contentView = ZeroAdbMirrorWindowView(
            receiver: receiver,
            deviceName: deviceName,
            onSwitchToScrcpy: onSwitchToScrcpy,
            onDropFiles: onDropFiles,
            onDragOutFileURL: onDragOutFileURL
        )

        if let existing = window {
            existing.title = "\(deviceName) — DroidLink Zero-ADB Pro Mirror"
            existing.contentView = NSHostingView(rootView: contentView)
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let hosting = NSHostingView(rootView: contentView)
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 440, height: 860),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.title = "\(deviceName) — DroidLink Zero-ADB Pro Mirror"
        win.contentView = hosting
        win.isReleasedWhenClosed = false
        win.center()
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        window = win
    }

    public func close() {
        window?.close()
        window = nil
    }
}

public struct ZeroAdbMirrorWindowView: View {
    @ObservedObject var receiver: ZeroAdbMirrorReceiver
    let deviceName: String
    var onSwitchToScrcpy: (() -> Void)?
    var onDropFiles: (([URL]) -> Void)?
    var onDragOutFileURL: (() -> URL?)?

    @State private var scaleMode: MirrorScaleMode = .fit
    @State private var manualRotationSteps: Int = 0 // 0, 1, 2, 3 -> 0°, 90°, 180°, 270°
    @State private var isDropTargeted: Bool = false
    @State private var dropBannerText: String?

    public var body: some View {
        VStack(spacing: 0) {
            // Top Pro Status & Control Bar
            HStack(spacing: 8) {
                Circle()
                    .fill(receiver.isStreaming ? Color.green : Color.orange)
                    .frame(width: 8, height: 8)
                Text(receiver.statusMessage)
                    .font(.system(size: 11.5, weight: .medium))
                    .lineLimit(1)
                Spacer()

                if receiver.isStreaming {
                    Text("\(Int(receiver.fps.rounded())) fps")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.green.opacity(0.15), in: Capsule())
                        .foregroundStyle(.green)
                }

                // 60 / 120 FPS Toggle
                Button {
                    receiver.setTargetFps(receiver.targetFps >= 90 ? 60 : 120)
                } label: {
                    Text(receiver.targetFps >= 90 ? "120Hz" : "60Hz")
                        .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .tint(receiver.targetFps >= 90 ? .purple : .secondary)
                .help("Toggle between 60 FPS and 120 FPS ProMotion target")

                // Internal Audio Toggle / Mute
                Button {
                    if !receiver.includeAudio {
                        receiver.setIncludeAudio(true)
                        receiver.isAudioMuted = false
                    } else {
                        receiver.isAudioMuted.toggle()
                    }
                } label: {
                    Image(systemName: (!receiver.includeAudio || receiver.isAudioMuted) ? "speaker.slash.fill" : "speaker.wave.2.fill")
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .tint(receiver.audioActive && !receiver.isAudioMuted ? .blue : .secondary)
                .help("Toggle or mute Android 10+ internal audio sync")

                // Fit / Fill / 1:1 Scale Mode
                Button(scaleMode.rawValue) {
                    scaleMode = scaleMode.next
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .help("Cycle scaling: Fit / Fill / 1:1 native pixels")

                // Rotate 90° Override
                Button {
                    manualRotationSteps = (manualRotationSteps + 1) % 4
                } label: {
                    Image(systemName: "rotate.right")
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .help("Rotate mirror display 90° clockwise")

                // Privacy Shield Blackout Toggle
                Button {
                    receiver.togglePrivacyBlackout()
                } label: {
                    Image(systemName: receiver.privacyBlackoutActive ? "eye.slash.fill" : "eye.fill")
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .tint(receiver.privacyBlackoutActive ? .orange : .secondary)
                .help("Toggle Mirroring Privacy Shield blackout overlay")

                if let onSwitchToScrcpy {
                    Button("ADB") { onSwitchToScrcpy() }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                        .help("Switch to optional scrcpy/ADB power-user mode")
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(.ultraThinMaterial)

            Divider()

            if let warning = receiver.accessibilityWarning {
                HStack(spacing: 8) {
                    Image(systemName: "hand.tap.fill")
                        .foregroundStyle(.orange)
                    Text(warning)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                    Spacer()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.orange.opacity(0.14))
            }

            // Live Metal-Backed Zero-Copy VSync Surface + Interactive Pointer/Scroll/Drop Overlay
            ZStack {
                Color.black

                GeometryReader { geo in
                    let rawSize = CGSize(
                        width: max(1, receiver.frameWidth > 0 ? receiver.frameWidth : 1080),
                        height: max(1, receiver.frameHeight > 0 ? receiver.frameHeight : 2400)
                    )
                    let displayRect = computeDisplayRect(
                        frameSize: rawSize,
                        container: geo.size,
                        mode: scaleMode,
                        rotatedQuarterTurns: manualRotationSteps
                    )

                    ZStack {
                        Group {
                            // Zero-copy Metal-backed AVSampleBufferDisplayLayer
                            MetalMirrorDisplayView(
                                receiver: receiver,
                                videoGravity: scaleMode.videoGravity
                            )
                            .frame(width: displayRect.width, height: displayRect.height)
                            .blur(radius: receiver.privacyBlurActive && !receiver.privacyBlackoutActive ? 24 : 0)

                            if !receiver.hasRenderedZeroCopyFrame, let fallbackFrame = receiver.latestFrame {
                                Image(nsImage: NSImage(
                                    cgImage: fallbackFrame,
                                    size: NSSize(width: fallbackFrame.width, height: fallbackFrame.height)
                                ))
                                .resizable()
                                .aspectRatio(contentMode: scaleMode == .fill ? .fill : .fit)
                                .frame(width: displayRect.width, height: displayRect.height)
                                .blur(radius: receiver.privacyBlurActive && !receiver.privacyBlackoutActive ? 24 : 0)
                            }
                        }
                        .opacity(receiver.privacyBlackoutActive ? 0.0 : 1.0)
                        .rotationEffect(.degrees(Double(manualRotationSteps * 90)))
                        .position(x: displayRect.midX, y: displayRect.midY)

                        // Pointer, Drag, Scroll, and Keyboard capture aligned to displayRect
                        if receiver.hasReceivedVideoFrame && !receiver.privacyBlackoutActive {
                            MirrorInteractiveOverlay(
                                rotationQuarterTurns: manualRotationSteps,
                                onTap: { norm in
                                    receiver.sendInput(MirrorInputPayload(action: "tap", normX: norm.x, normY: norm.y))
                                },
                                onDragEnd: { start, end, durationMs in
                                    receiver.sendInput(MirrorInputPayload(
                                        action: "swipe",
                                        normX: start.x,
                                        normY: start.y,
                                        endNormX: end.x,
                                        endNormY: end.y,
                                        durationMs: durationMs
                                    ))
                                },
                                onScroll: { norm, dx, dy in
                                    receiver.sendInput(MirrorInputPayload(
                                        action: "scroll",
                                        normX: norm.x,
                                        normY: norm.y,
                                        deltaX: dx,
                                        deltaY: dy,
                                        durationMs: 120
                                    ))
                                },
                                onKeyText: { text in
                                    receiver.sendInput(MirrorInputPayload(action: "text", text: text))
                                }
                            )
                            .frame(width: displayRect.width, height: displayRect.height)
                            .position(x: displayRect.midX, y: displayRect.midY)
                        }
                    }
                }

                // Privacy Shield Blackout / Blur Protection Overlay
                if receiver.privacyBlackoutActive || receiver.privacyBlurActive {
                    VStack(spacing: 10) {
                        Image(systemName: receiver.privacyBlackoutActive ? "lock.shield.fill" : "eye.slash.circle.fill")
                            .font(.system(size: 34))
                            .foregroundStyle(.orange)
                        Text(receiver.privacyBlackoutActive ? "Privacy Blackout Active" : "Sensitive Content Blurred")
                            .font(.headline)
                            .foregroundStyle(.white)
                        Text("Protected by DroidLink Privacy Shield. Sensitive screen content is concealed locally.")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.78))
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 280)
                        if receiver.privacyBlackoutActive {
                            Button("Resume Mirror View") {
                                receiver.togglePrivacyBlackout()
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.orange)
                            .controlSize(.small)
                        }
                    }
                    .padding(20)
                    .background(Color.black.opacity(receiver.privacyBlackoutActive ? 0.92 : 0.65), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }

                if !receiver.hasReceivedVideoFrame {
                    VStack(spacing: 12) {
                        ProgressView()
                            .controlSize(.regular)
                        Text("Zero-ADB Pro Mirroring to \(deviceName)")
                            .font(.headline)
                            .foregroundStyle(.white)
                        Text(receiver.statusMessage)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.orange)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 320)
                        Text("Approve the screen capture prompt on Android. Supports 60/120 FPS Metal VSync, internal audio, and Drag & Drop—with Developer Options OFF.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 320)
                        Button("Request Mirror Start") {
                            receiver.startMirrorSession(deviceId: receiver.peerDeviceId)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .padding(24)
                }

                // Finder/Desktop -> Mirrored Android Drag-and-Drop Overlay
                if isDropTargeted {
                    RoundedRectangle(cornerRadius: 16)
                        .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [8, 6]))
                        .background(Color.accentColor.opacity(0.18), in: RoundedRectangle(cornerRadius: 16))
                        .overlay(
                            VStack(spacing: 8) {
                                Image(systemName: "arrow.down.doc.fill")
                                    .font(.system(size: 36))
                                    .foregroundStyle(.white)
                                Text("Drop to Send or Install .apk on \(deviceName)")
                                    .font(.headline)
                                    .foregroundStyle(.white)
                                Text("Encrypted mTLS 1.3 transfer · .apk launches verified Zero-ADB installer")
                                    .font(.caption)
                                    .foregroundStyle(.white.opacity(0.85))
                            }
                        )
                        .padding(14)
                        .allowsHitTesting(false)
                }

                // Drop confirmation toast
                if let banner = dropBannerText {
                    VStack {
                        Spacer()
                        Label(banner, systemImage: "checkmark.circle.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(Color.black.opacity(0.82), in: Capsule())
                            .padding(.bottom, 16)
                    }
                    .transition(.opacity)
                    .allowsHitTesting(false)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
                handleFileDrop(providers: providers)
            }

            Divider()

            // Bottom Android Navigation + Drag-Out Chip + Stream Controls
            HStack(spacing: 8) {
                navButton("chevron.left", help: "Back") {
                    receiver.sendInput(MirrorInputPayload(action: "global_action", globalAction: "back"))
                }
                navButton("circle", help: "Home") {
                    receiver.sendInput(MirrorInputPayload(action: "global_action", globalAction: "home"))
                }
                navButton("square.on.square", help: "Recents") {
                    receiver.sendInput(MirrorInputPayload(action: "global_action", globalAction: "recents"))
                }
                navButton("bell", help: "Notifications") {
                    receiver.sendInput(MirrorInputPayload(action: "global_action", globalAction: "notifications"))
                }
                navButton("camera.viewfinder", help: "Screenshot") {
                    receiver.sendInput(MirrorInputPayload(action: "global_action", globalAction: "screenshot"))
                }

                Spacer()

                // Mirrored Android -> Mac Drag-Out chip for latest received file
                if let dragURL = onDragOutFileURL?() {
                    Label(dragURL.lastPathComponent, systemImage: "doc.on.doc")
                        .font(.system(size: 10.5, weight: .medium))
                        .lineLimit(1)
                        .frame(maxWidth: 110)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.accentColor.opacity(0.14), in: Capsule())
                        .help("Drag this chip to Finder or Desktop to copy the latest Android file")
                        .onDrag {
                            NSItemProvider(contentsOf: dragURL) ?? NSItemProvider(object: dragURL as NSURL)
                        }
                }

                Button {
                    receiver.requestKeyFrame()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Request fresh H.264 keyframe")

                Button(receiver.isStreaming ? "Stop" : "Start") {
                    if receiver.isStreaming {
                        receiver.stopMirrorSession(notifyPeer: true)
                    } else {
                        receiver.startMirrorSession(deviceId: receiver.peerDeviceId)
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(receiver.isStreaming ? .red : .blue)
                .controlSize(.small)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(.ultraThinMaterial)
        }
    }

    private func handleFileDrop(providers: [NSItemProvider]) -> Bool {
        guard !providers.isEmpty else { return false }
        let group = DispatchGroup()
        let collector = LockedDropURLCollector()

        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            group.enter()
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                defer { group.leave() }
                if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                    collector.append(url)
                } else if let url = item as? URL {
                    collector.append(url)
                }
            }
        }

        group.notify(queue: .main) {
            let urls = collector.snapshot()
            guard !urls.isEmpty else { return }
            receiver.notifyMirrorFileDrop(urls: urls)
            onDropFiles?(urls)
            let hasApk = urls.contains { $0.pathExtension.lowercased() == "apk" }
            let label: String
            if hasApk && urls.count == 1 {
                label = "Installing \(urls[0].lastPathComponent) on \(deviceName) (Zero-ADB)…"
            } else if urls.count == 1 {
                label = "Sending \(urls[0].lastPathComponent) to \(deviceName)…"
            } else {
                label = "Sending \(urls.count) files to \(deviceName)…"
            }
            dropBannerText = label
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
                if dropBannerText == label { dropBannerText = nil }
            }
        }
        return true
    }

    private func navButton(_ systemName: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .frame(width: 22, height: 20)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .help(help)
    }

    private func computeDisplayRect(
        frameSize: CGSize,
        container: CGSize,
        mode: MirrorScaleMode,
        rotatedQuarterTurns: Int
    ) -> CGRect {
        guard frameSize.width > 0, frameSize.height > 0, container.width > 0, container.height > 0 else {
            return CGRect(origin: .zero, size: container)
        }
        let swapAxes = (rotatedQuarterTurns % 2) != 0
        let effectiveW = swapAxes ? frameSize.height : frameSize.width
        let effectiveH = swapAxes ? frameSize.width : frameSize.height

        switch mode {
        case .fill:
            return CGRect(origin: .zero, size: container)
        case .nativeOneToOne:
            let w = min(container.width, effectiveW / 2.0)
            let h = min(container.height, effectiveH / 2.0)
            return CGRect(x: (container.width - w) / 2, y: (container.height - h) / 2, width: w, height: h)
        case .fit:
            let scale = min(container.width / effectiveW, container.height / effectiveH)
            let w = effectiveW * scale
            let h = effectiveH * scale
            return CGRect(x: (container.width - w) / 2, y: (container.height - h) / 2, width: w, height: h)
        }
    }
}

// MARK: - Zero-Copy Metal-Backed AVSampleBufferDisplayLayer NSViewRepresentable

private struct MetalMirrorDisplayView: NSViewRepresentable {
    let receiver: ZeroAdbMirrorReceiver
    let videoGravity: AVLayerVideoGravity

    func makeNSView(context: Context) -> SampleBufferDisplayNSView {
        let view = SampleBufferDisplayNSView()
        view.displayLayer.videoGravity = videoGravity
        receiver.attachDisplayLayer(view.displayLayer)
        return view
    }

    func updateNSView(_ nsView: SampleBufferDisplayNSView, context: Context) {
        nsView.displayLayer.videoGravity = videoGravity
        receiver.attachDisplayLayer(nsView.displayLayer)
    }

    static func dismantleNSView(_ nsView: SampleBufferDisplayNSView, coordinator: ()) {
        nsView.displayLayer.flushAndRemoveImage()
    }
}

private final class SampleBufferDisplayNSView: NSView {
    let displayLayer = AVSampleBufferDisplayLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        displayLayer.backgroundColor = NSColor.black.cgColor
        displayLayer.videoGravity = .resizeAspect
        layer = displayLayer
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
        layer = displayLayer
    }

    override func layout() {
        super.layout()
        displayLayer.frame = bounds
    }
}

// MARK: - Interactive Pointer, Drag, Scroll, Keyboard Overlay

private struct MirrorInteractiveOverlay: NSViewRepresentable {
    let rotationQuarterTurns: Int
    let onTap: (CGPoint) -> Void
    let onDragEnd: (CGPoint, CGPoint, Int64) -> Void
    let onScroll: (CGPoint, Double, Double) -> Void
    let onKeyText: (String) -> Void

    func makeNSView(context: Context) -> InteractiveMirrorNSView {
        let view = InteractiveMirrorNSView()
        view.rotationQuarterTurns = rotationQuarterTurns
        view.onTap = onTap
        view.onDragEnd = onDragEnd
        view.onScroll = onScroll
        view.onKeyText = onKeyText
        return view
    }

    func updateNSView(_ nsView: InteractiveMirrorNSView, context: Context) {
        nsView.rotationQuarterTurns = rotationQuarterTurns
        nsView.onTap = onTap
        nsView.onDragEnd = onDragEnd
        nsView.onScroll = onScroll
        nsView.onKeyText = onKeyText
    }
}

private final class InteractiveMirrorNSView: NSView {
    var rotationQuarterTurns: Int = 0
    var onTap: ((CGPoint) -> Void)?
    var onDragEnd: ((CGPoint, CGPoint, Int64) -> Void)?
    var onScroll: ((CGPoint, Double, Double) -> Void)?
    var onKeyText: ((String) -> Void)?

    private var downPoint: CGPoint?
    private var downTime: Date = Date()

    override var acceptsFirstResponder: Bool { true }

    private func normalizedPoint(for event: NSEvent) -> CGPoint {
        let loc = convert(event.locationInWindow, from: nil)
        let w = max(1, bounds.width)
        let h = max(1, bounds.height)
        let rawX = max(0, min(1, loc.x / w))
        // Flip Y from AppKit bottom-left origin to Android top-left origin
        let rawY = max(0, min(1, 1.0 - (loc.y / h)))

        // Inverse-rotate normalized coordinates if the user applied a manual 90° rotation override
        switch rotationQuarterTurns % 4 {
        case 1: return CGPoint(x: rawY, y: 1.0 - rawX)
        case 2: return CGPoint(x: 1.0 - rawX, y: 1.0 - rawY)
        case 3: return CGPoint(x: 1.0 - rawY, y: rawX)
        default: return CGPoint(x: rawX, y: rawY)
        }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        downPoint = normalizedPoint(for: event)
        downTime = Date()
    }

    override func mouseUp(with event: NSEvent) {
        let end = normalizedPoint(for: event)
        guard let start = downPoint else {
            onTap?(end)
            return
        }
        downPoint = nil
        let dist = hypot(end.x - start.x, end.y - start.y)
        let elapsedMs = max(40, min(900, Int64(Date().timeIntervalSince(downTime) * 1000)))
        if dist < 0.015 {
            onTap?(end)
        } else {
            onDragEnd?(start, end, elapsedMs)
        }
    }

    override func scrollWheel(with event: NSEvent) {
        let norm = normalizedPoint(for: event)
        let dx = Double(event.scrollingDeltaX) / 120.0
        let dy = Double(event.scrollingDeltaY) / 120.0
        if abs(dx) > 0.01 || abs(dy) > 0.01 {
            onScroll?(norm, dx, dy)
        }
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 51 { // Delete / Backspace
            onKeyText?("\u{08}")
            return
        }
        if event.keyCode == 36 || event.keyCode == 76 { // Return / Enter
            onKeyText?("\n")
            return
        }
        if let chars = event.characters, !chars.isEmpty {
            onKeyText?(chars)
        }
    }
}

private final class LockedDropURLCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var urls: [URL] = []

    func append(_ url: URL) {
        lock.withLock {
            urls.append(url)
        }
    }

    func snapshot() -> [URL] {
        lock.withLock {
            urls
        }
    }
}

