// Built with DroidLink by Vaibhav Tripathi.

import DroidLinkCore
import SwiftUI
import UIKit

public struct TrackpadView: View {
    @EnvironmentObject private var manager: IOSConnectionManager
    @State private var keyboardText: String = ""
    @State private var showKeyboardInput: Bool = false
    @State private var selectedMode: Int = 0 // 0 = Trackpad, 1 = Macro Deck

    public init() {}

    public var body: some View {
        VStack(spacing: 12) {
            statusHeader

            Picker("Control Mode", selection: $selectedMode) {
                Text("Trackpad").tag(0)
                Text("Macro Deck").tag(1)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)

            if selectedMode == 1 {
                MacroDeckView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                if !manager.trackpad.macAccessibilityGranted {
                    DroidLinkCard(padding: 12) {
                        Label(
                            manager.trackpad.guidanceMessage ?? "Grant Accessibility permission to DroidLink in macOS System Settings -> Privacy & Security.",
                            systemImage: "exclamationmark.triangle.fill"
                        )
                        .font(.caption)
                        .foregroundStyle(DroidLinkTheme.amber)
                    }
                    .padding(.horizontal)
                }

                shortcutToolbar

                if showKeyboardInput {
                    HStack(spacing: 8) {
                        TextField("Type text to send to Mac...", text: $keyboardText)
                            .textFieldStyle(.roundedBorder)
                            .submitLabel(.send)
                            .onSubmit {
                                sendTypedText()
                            }
                        Button("Send") {
                            sendTypedText()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(DroidLinkTheme.cobalt)
                    }
                    .padding(.horizontal)
                }

                MultiTouchTrackpadSurface(service: manager.trackpad)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .strokeBorder(
                                manager.trackpad.isSessionActive ? DroidLinkTheme.cobalt.opacity(0.5) : Color.primary.opacity(0.1),
                                lineWidth: 1.5
                            )
                    )
                    .overlay(alignment: .bottom) {
                        Text("1-finger move/tap • 2-finger scroll/right-click • Pinch to zoom")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .padding(.bottom, 10)
                            .allowsHitTesting(false)
                    }
                    .padding(.horizontal)

                HStack(spacing: 12) {
                    Button {
                        manager.trackpad.sendLeftClick(clickCount: 1)
                    } label: {
                        Text("Left Click")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.bordered)

                    Button {
                        manager.trackpad.sendRightClick(clickCount: 1)
                    } label: {
                        Text("Right Click")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.bordered)
                }
                .padding(.horizontal)
                .padding(.bottom, 8)
            }
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(selectedMode == 1 ? "Touch Macro Deck" : "Mac Trackpad")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if manager.isConnected {
                manager.trackpad.startSession()
            }
        }
        .onDisappear {
            manager.trackpad.stopSession()
        }
    }

    private var statusHeader: some View {
        HStack {
            StatusPillView(
                text: manager.trackpad.isSessionActive ? "Trackpad Active" : "Paused",
                color: manager.trackpad.isSessionActive ? DroidLinkTheme.emerald : .secondary
            )
            if let rtt = manager.trackpad.lastRttMs {
                StatusPillView(text: "\(rtt) ms UDP", color: DroidLinkTheme.cobalt, icon: "bolt.fill")
            }
            Spacer()
            Button {
                showKeyboardInput.toggle()
            } label: {
                Image(systemName: showKeyboardInput ? "keyboard.chevron.compact.down" : "keyboard")
                    .font(.title3)
            }
            .accessibilityLabel("Toggle Keyboard Input")
        }
        .padding(.horizontal)
        .padding(.top, 4)
    }

    private var shortcutToolbar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                shortcutButton("⌘C") { manager.trackpad.sendKeyShortcut(macKeyCode: MacKeyCodes.keyC, modifiers: .command) }
                shortcutButton("⌘V") { manager.trackpad.sendKeyShortcut(macKeyCode: MacKeyCodes.keyV, modifiers: .command) }
                shortcutButton("⌘Z") { manager.trackpad.sendKeyShortcut(macKeyCode: MacKeyCodes.keyZ, modifiers: .command) }
                shortcutButton("⌘Tab") { manager.trackpad.sendKeyShortcut(macKeyCode: MacKeyCodes.keyTab, modifiers: .command) }
                shortcutButton("Spotlight") { manager.trackpad.sendKeyShortcut(macKeyCode: MacKeyCodes.keySpace, modifiers: .command) }
                shortcutButton("Esc") { manager.trackpad.sendKeyShortcut(macKeyCode: MacKeyCodes.keyEscape) }
                shortcutButton("⏎") { manager.trackpad.sendKeyShortcut(macKeyCode: MacKeyCodes.keyReturn) }
                shortcutButton("⌫") { manager.trackpad.sendKeyShortcut(macKeyCode: MacKeyCodes.keyDelete) }
                shortcutButton("◀︎") { manager.trackpad.sendKeyShortcut(macKeyCode: MacKeyCodes.keyLeftArrow) }
                shortcutButton("▶︎") { manager.trackpad.sendKeyShortcut(macKeyCode: MacKeyCodes.keyRightArrow) }
                shortcutButton("⏯") { manager.trackpad.sendMediaKey(MacMediaKeys.playPause) }
                shortcutButton("🔊") { manager.trackpad.sendMediaKey(MacMediaKeys.soundUp) }
                shortcutButton("🔉") { manager.trackpad.sendMediaKey(MacMediaKeys.soundDown) }
            }
            .padding(.horizontal)
        }
    }

    private func shortcutButton(_ label: String, action: @escaping () -> Void) -> some View {
        Button(label, action: action)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
            )
    }

    private func sendTypedText() {
        let text = keyboardText
        guard !text.isEmpty else { return }
        manager.trackpad.sendUnicodeText(text)
        keyboardText = ""
    }
}

private struct MultiTouchTrackpadSurface: UIViewRepresentable {
    let service: IOSTrackpadService

    func makeCoordinator() -> Coordinator {
        Coordinator(service: service)
    }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isMultipleTouchEnabled = true
        view.backgroundColor = .clear

        let oneFingerPan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleOneFingerPan(_:)))
        oneFingerPan.minimumNumberOfTouches = 1
        oneFingerPan.maximumNumberOfTouches = 1
        view.addGestureRecognizer(oneFingerPan)

        let twoFingerPan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTwoFingerScroll(_:)))
        twoFingerPan.minimumNumberOfTouches = 2
        twoFingerPan.maximumNumberOfTouches = 2
        view.addGestureRecognizer(twoFingerPan)

        let singleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleSingleTap(_:)))
        singleTap.numberOfTapsRequired = 1
        singleTap.numberOfTouchesRequired = 1
        view.addGestureRecognizer(singleTap)

        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        doubleTap.numberOfTouchesRequired = 1
        singleTap.require(toFail: doubleTap)
        view.addGestureRecognizer(doubleTap)

        let twoFingerTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTwoFingerTap(_:)))
        twoFingerTap.numberOfTapsRequired = 1
        twoFingerTap.numberOfTouchesRequired = 2
        view.addGestureRecognizer(twoFingerTap)

        let pinch = UIPinchGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handlePinch(_:)))
        view.addGestureRecognizer(pinch)

        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {}

    @MainActor
    final class Coordinator: NSObject {
        private let service: IOSTrackpadService
        private var lastPanPoint: CGPoint = .zero
        private var lastScrollPoint: CGPoint = .zero
        private var lastPinchScale: CGFloat = 1.0

        init(service: IOSTrackpadService) {
            self.service = service
        }

        @objc func handleOneFingerPan(_ gesture: UIPanGestureRecognizer) {
            let point = gesture.translation(in: gesture.view)
            switch gesture.state {
            case .began:
                lastPanPoint = point
            case .changed:
                let dx = Float(point.x - lastPanPoint.x)
                let dy = Float(point.y - lastPanPoint.y)
                lastPanPoint = point
                service.sendCursorMove(dx: dx, dy: dy)
            default:
                lastPanPoint = .zero
            }
        }

        @objc func handleTwoFingerScroll(_ gesture: UIPanGestureRecognizer) {
            let point = gesture.translation(in: gesture.view)
            switch gesture.state {
            case .began:
                lastScrollPoint = point
            case .changed:
                let dx = Float(point.x - lastScrollPoint.x)
                let dy = Float(point.y - lastScrollPoint.y)
                lastScrollPoint = point
                service.sendScroll(dx: dx, dy: dy, phase: 1)
            case .ended, .cancelled:
                service.sendScroll(dx: 0, dy: 0, phase: 2)
                lastScrollPoint = .zero
            default:
                break
            }
        }

        @objc func handleSingleTap(_ gesture: UITapGestureRecognizer) {
            service.sendLeftClick(clickCount: 1)
        }

        @objc func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
            service.sendLeftClick(clickCount: 2)
        }

        @objc func handleTwoFingerTap(_ gesture: UITapGestureRecognizer) {
            service.sendRightClick(clickCount: 1)
        }

        @objc func handlePinch(_ gesture: UIPinchGestureRecognizer) {
            switch gesture.state {
            case .began:
                lastPinchScale = gesture.scale
            case .changed:
                let delta = Float(gesture.scale - lastPinchScale)
                lastPinchScale = gesture.scale
                service.sendPinchZoom(scaleDelta: delta)
            default:
                lastPinchScale = 1.0
            }
        }
    }
}
