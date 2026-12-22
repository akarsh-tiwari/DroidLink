import AppKit
import DroidLinkCore
import SwiftUI

/// Native macOS Zero-ADB Phone Mirroring Window with mouse, drag, scroll, keyboard, and Android navigation bar.
@MainActor
public final class ZeroAdbMirrorWindowController {
    public static let shared = ZeroAdbMirrorWindowController()
    private var window: NSWindow?

    public func show(receiver: ZeroAdbMirrorReceiver, deviceName: String, onOpenScrcpyPowerMode: (() -> Void)? = nil) {
        if let existing = window {
            existing.title = "\(deviceName) — DroidLink Zero-ADB Mirror"
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let contentView = ZeroAdbMirrorWindowView(
            receiver: receiver,
            deviceName: deviceName,
            onOpenScrcpyPowerMode: onOpenScrcpyPowerMode
        )
        let hosting = NSHostingView(rootView: contentView)
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 840),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.title = "\(deviceName) — DroidLink Zero-ADB Mirror"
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
    var onOpenScrcpyPowerMode: (() -> Void)?

    @State private var dragStartNorm: CGPoint?
    @State private var keyInputText: String = ""

    public var body: some View {
        VStack(spacing: 0) {
            // Top Status Bar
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
                Label("mTLS 1.3", systemImage: "lock.shield.fill")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.blue)
                if let onOpenScrcpyPowerMode {
                    Button("ADB Mode") { onOpenScrcpyPowerMode() }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                        .help("Optional scrcpy/ADB power-user mirroring mode")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.ultraThinMaterial)

            Divider()

            // Live Decoded Surface with Direct Pointer & Scroll Input
            ZStack {
                Color.black
                if let cgImage = receiver.latestFrame {
                    GeometryReader { geo in
                        let imgSize = CGSize(width: cgImage.width, height: cgImage.height)
                        let fitted = fittedRect(imageSize: imgSize, container: geo.size)
                        Image(decorative: cgImage, scale: 1.0)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: fitted.width, height: fitted.height)
                            .position(x: fitted.midX, y: fitted.midY)
                            .overlay(
                                MirrorInteractiveOverlay(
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
                                .frame(width: fitted.width, height: fitted.height)
                                .position(x: fitted.midX, y: fitted.midY)
                            )
                    }
                } else {
                    VStack(spacing: 12) {
                        ProgressView()
                            .controlSize(.regular)
                        Text("Zero-ADB Mirroring to \(deviceName)")
                            .font(.headline)
                            .foregroundStyle(.white)
                        Text("Approve the screen capture prompt on Android. No USB Debugging or Developer Options required.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 300)
                        Button("Request Mirror Start") {
                            receiver.startMirrorSession(deviceId: receiver.peerDeviceId)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .padding(24)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()

            // Bottom Android Navigation + Keyboard Bar (AccessibilityService Global Actions)
            HStack(spacing: 10) {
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
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.ultraThinMaterial)
        }
    }

    private func navButton(_ systemName: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .frame(width: 24, height: 22)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .help(help)
    }

    private func fittedRect(imageSize: CGSize, container: CGSize) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0, container.width > 0, container.height > 0 else {
            return CGRect(origin: .zero, size: container)
        }
        let scale = min(container.width / imageSize.width, container.height / imageSize.height)
        let w = imageSize.width * scale
        let h = imageSize.height * scale
        return CGRect(x: (container.width - w) / 2, y: (container.height - h) / 2, width: w, height: h)
    }
}

/// AppKit NSView capturing mouse clicks, drags, scroll wheel events, and keystrokes over the mirrored frame.
private struct MirrorInteractiveOverlay: NSViewRepresentable {
    let onTap: (CGPoint) -> Void
    let onDragEnd: (CGPoint, CGPoint, Int64) -> Void
    let onScroll: (CGPoint, Double, Double) -> Void
    let onKeyText: (String) -> Void

    func makeNSView(context: Context) -> InteractiveMirrorNSView {
        let view = InteractiveMirrorNSView()
        view.onTap = onTap
        view.onDragEnd = onDragEnd
        view.onScroll = onScroll
        view.onKeyText = onKeyText
        return view
    }

    func updateNSView(_ nsView: InteractiveMirrorNSView, context: Context) {
        nsView.onTap = onTap
        nsView.onDragEnd = onDragEnd
        nsView.onScroll = onScroll
        nsView.onKeyText = onKeyText
    }
}

private final class InteractiveMirrorNSView: NSView {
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
        let nx = max(0, min(1, loc.x / w))
        // Flip Y from AppKit bottom-left origin to Android top-left origin
        let ny = max(0, min(1, 1.0 - (loc.y / h)))
        return CGPoint(x: nx, y: ny)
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
            onKeyText?("\b")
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
