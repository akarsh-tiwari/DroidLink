// Built with DroidLink by Vaibhav Tripathi.

import AVFoundation
import DroidLinkCore
import SwiftUI

public struct CameraStreamView: View {
    @EnvironmentObject private var manager: IOSConnectionManager
    @State private var showingSidecarDisplay = false

    public init() {}

    public var body: some View {
        VStack(spacing: 14) {
            ZStack(alignment: .topLeading) {
                if manager.cameraStream.cameraPermissionGranted {
                    CameraPreviewRepresentable(session: manager.cameraStream.captureSession)
                        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                } else {
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .fill(Color.black.opacity(0.85))
                        .overlay {
                            VStack(spacing: 10) {
                                Image(systemName: "video.slash.fill")
                                    .font(.largeTitle)
                                    .foregroundStyle(.white.opacity(0.75))
                                Text("Camera Permission Needed")
                                    .font(.headline)
                                    .foregroundStyle(.white)
                                Button("Enable Camera") {
                                    Task { await manager.cameraStream.requestPermissionsAndPreparePreview() }
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(DroidLinkTheme.cobalt)
                            }
                        }
                }

                HStack {
                    StatusPillView(
                        text: manager.cameraStream.isStreaming ? "LIVE • \(String(format: "%.0f", manager.cameraStream.liveFps)) FPS" : manager.cameraStream.statusText,
                        color: manager.cameraStream.isStreaming ? DroidLinkTheme.emerald : DroidLinkTheme.cobalt,
                        icon: manager.cameraStream.isStreaming ? "record.circle.fill" : "video.fill"
                    )
                    Spacer()
                    StatusPillView(text: manager.cameraStream.resolution.rawValue, color: .white.opacity(0.9))
                }
                .padding(12)
            }
            .frame(maxHeight: .infinity)
            .padding(.horizontal)

            DroidLinkCard(padding: 14) {
                VStack(spacing: 12) {
                    Picker("Resolution", selection: Binding(
                        get: { manager.cameraStream.resolution },
                        set: { manager.cameraStream.updateResolution($0) }
                    )) {
                        ForEach(CameraStreamResolution.allCases) { preset in
                            Text("H.264 \(preset.rawValue)").tag(preset)
                        }
                    }
                    .pickerStyle(.segmented)

                    HStack(spacing: 12) {
                        Button {
                            manager.cameraStream.flipCamera()
                        } label: {
                            Label("Flip", systemImage: "camera.rotate.fill")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)

                        Button {
                            manager.cameraStream.setTorch(!manager.cameraStream.torchEnabled)
                        } label: {
                            Label("Torch", systemImage: manager.cameraStream.torchEnabled ? "flashlight.on.fill" : "flashlight.off.fill")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .disabled(manager.cameraStream.cameraPosition == .front)

                        Button {
                            manager.cameraStream.toggleMicMute()
                        } label: {
                            Label(manager.cameraStream.micMuted ? "Muted" : "Mic", systemImage: manager.cameraStream.micMuted ? "mic.slash.fill" : "mic.fill")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                    }

                    Button {
                        if manager.cameraStream.isStreaming {
                            manager.cameraStream.stopStreaming()
                        } else {
                            manager.cameraStream.startStreaming()
                        }
                    } label: {
                        Label(
                            manager.cameraStream.isStreaming ? "Stop Virtual Webcam" : "Stream to Mac Virtual Webcam",
                            systemImage: manager.cameraStream.isStreaming ? "stop.circle.fill" : "play.circle.fill"
                        )
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(manager.cameraStream.isStreaming ? DroidLinkTheme.crimson : DroidLinkTheme.emerald)
                    .disabled(!manager.isConnected && !manager.cameraStream.isStreaming)
                    Button {
                        showingSidecarDisplay = true
                    } label: {
                        Label("Launch Wireless Second Display (Sidecar)", systemImage: "display")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.bordered)
                    .tint(DroidLinkTheme.skyBlue)
                    .disabled(!manager.isConnected)
                }
            }
            .padding(.horizontal)
            .padding(.bottom, 8)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Mirror & Virtual AV")
        .navigationBarTitleDisplayMode(.inline)
        .fullScreenCover(isPresented: $showingSidecarDisplay) {
            SidecarDisplayView()
                .environmentObject(manager)
        }
        .task {
            await manager.cameraStream.requestPermissionsAndPreparePreview()
        }
    }
}

private struct CameraPreviewRepresentable: UIViewRepresentable {
    let session: AVCaptureSession

    func makeUIView(context: Context) -> PreviewUIView {
        let view = PreviewUIView()
        view.videoPreviewLayer.session = session
        view.videoPreviewLayer.videoGravity = .resizeAspectFill
        return view
    }

    func updateUIView(_ uiView: PreviewUIView, context: Context) {
        uiView.videoPreviewLayer.session = session
    }

    final class PreviewUIView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var videoPreviewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }
}
