// Built with DroidLink by Vaibhav Tripathi.

import DroidLinkCore
import SwiftUI

#if os(iOS)
#if canImport(AVFoundation)
import AVFoundation
#endif
#if canImport(UIKit)
import UIKit
#endif

/// `[FEAT-5]` Fullscreen iOS 16+ / iPadOS Sidecar Wireless Second Display view.
/// Hosts `AVSampleBufferDisplayLayer` (hardware VideoToolbox HEVC/H.265) and captures
/// multi-touch + Apple Pencil pressure & tilt coordinates back to macOS over mTLS 1.3.
@available(iOS 16.0, *)
public struct SidecarDisplayView: View {
    @EnvironmentObject private var manager: IOSConnectionManager
    @Environment(\.dismiss) private var dismiss
    @State private var hudVisible: Bool = true

    public init() {}

    public var body: some View {
        ZStack(alignment: .top) {
            Color(red: 0.043, green: 0.059, blue: 0.090) // Obsidian-Slate #0B0F17
                .ignoresSafeArea()

            SidecarDisplayCanvasRepresentable(
                displayLayer: manager.sidecarDisplay.displayLayer,
                sessionIdProvider: { manager.sidecarDisplay.activeSessionId },
                onTouchPayload: { payload in
                    manager.sidecarDisplay.sendTouch(payload)
                }
            )
            .ignoresSafeArea()

            if hudVisible {
                HStack(spacing: 12) {
                    Circle()
                        .fill(manager.sidecarDisplay.isActive ? DroidLinkTheme.emerald : DroidLinkTheme.skyBlue)
                        .frame(width: 8, height: 8)

                    Label(
                        "\(manager.sidecarDisplay.resolutionWidth)×\(manager.sidecarDisplay.resolutionHeight) · \(Int(manager.sidecarDisplay.liveFps)) FPS · \(manager.sidecarDisplay.activeCodecLabel)",
                        systemImage: "display"
                    )
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.white)

                    if let pressure = manager.sidecarDisplay.lastPencilPressure {
                        Label(String(format: "%.0f%%", pressure * 100), systemImage: "pencil.tip")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(DroidLinkTheme.emerald)
                    }

                    Button {
                        hudVisible = false
                    } label: {
                        Image(systemName: "eye.slash.fill")
                            .foregroundStyle(.white.opacity(0.85))
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel("Hide Display HUD")

                    Button {
                        manager.sidecarDisplay.stopDisplaySession(notifyMac: true)
                        dismiss()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(DroidLinkTheme.crimson)
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel("Disconnect Extended Display")
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 4)
                .background(
                    Capsule()
                        .fill(Color(red: 0.075, green: 0.102, blue: 0.149).opacity(0.92))
                        .overlay(Capsule().stroke(Color(red: 0.118, green: 0.161, blue: 0.231), lineWidth: 1))
                )
                .padding(.top, 12)
            } else {
                HStack {
                    Spacer()
                    Button {
                        hudVisible = true
                    } label: {
                        Image(systemName: "eye.fill")
                            .foregroundStyle(DroidLinkTheme.skyBlue)
                            .frame(width: 44, height: 44)
                            .background(Circle().fill(Color.black.opacity(0.65)))
                    }
                    .accessibilityLabel("Show Display HUD")
                }
                .padding()
            }

            if let error = manager.sidecarDisplay.errorMessage {
                VStack {
                    Spacer()
                    Text(error)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(Color(red: 0.075, green: 0.102, blue: 0.149).opacity(0.95))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                                        .stroke(DroidLinkTheme.crimson, lineWidth: 1)
                                )
                        )
                        .padding()
                }
            }
        }
        .statusBarHidden(true)
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            if !manager.sidecarDisplay.isActive {
                manager.sidecarDisplay.startDisplaySession()
            }
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }
}

@available(iOS 16.0, *)
private struct SidecarDisplayCanvasRepresentable: UIViewRepresentable {
    let displayLayer: AVSampleBufferDisplayLayer
    let sessionIdProvider: () -> String?
    let onTouchPayload: (ExtDisplayTouchPayload) -> Void

    func makeUIView(context: Context) -> SidecarTouchSurfaceView {
        let view = SidecarTouchSurfaceView(displayLayer: displayLayer)
        view.sessionIdProvider = sessionIdProvider
        view.onTouchPayload = onTouchPayload
        return view
    }

    func updateUIView(_ uiView: SidecarTouchSurfaceView, context: Context) {
        uiView.sessionIdProvider = sessionIdProvider
        uiView.onTouchPayload = onTouchPayload
    }
}

@available(iOS 16.0, *)
private final class SidecarTouchSurfaceView: UIView {
    private let sampleDisplayLayer: AVSampleBufferDisplayLayer
    private var pointerIds: [ObjectIdentifier: Int] = [:]
    private var nextPointerId: Int = 0

    var sessionIdProvider: (() -> String?)?
    var onTouchPayload: ((ExtDisplayTouchPayload) -> Void)?

    init(displayLayer: AVSampleBufferDisplayLayer) {
        self.sampleDisplayLayer = displayLayer
        super.init(frame: .zero)
        isMultipleTouchEnabled = true
        backgroundColor = .black
        layer.addSublayer(displayLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        sampleDisplayLayer.frame = bounds
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        forward(touches, action: "down")
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        forward(touches, action: "move")
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        forward(touches, action: "up")
        for touch in touches {
            pointerIds.removeValue(forKey: ObjectIdentifier(touch))
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        forward(touches, action: "cancel")
        for touch in touches {
            pointerIds.removeValue(forKey: ObjectIdentifier(touch))
        }
    }

    private func forward(_ touches: Set<UITouch>, action: String) {
        guard let sessionId = sessionIdProvider?(), bounds.width > 0, bounds.height > 0 else { return }
        for touch in touches {
            let key = ObjectIdentifier(touch)
            let pointerId: Int
            if let existing = pointerIds[key] {
                pointerId = existing
            } else {
                pointerId = nextPointerId
                nextPointerId += 1
                pointerIds[key] = pointerId
            }
            let payload = IOSSidecarStylusMapper.makeTouchPayload(
                sessionId: sessionId,
                action: action,
                pointerId: pointerId,
                location: touch.location(in: self),
                bounds: bounds.size,
                force: touch.force,
                maxForce: touch.maximumPossibleForce,
                altitudeAngle: touch.altitudeAngle,
                azimuthAngle: touch.azimuthAngle(in: self),
                isPencil: touch.type == .pencil
            )
            onTouchPayload?(payload)
        }
    }
}
#endif
