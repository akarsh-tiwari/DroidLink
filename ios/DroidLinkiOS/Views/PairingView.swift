// Built with DroidLink by Vaibhav Tripathi.

import AVFoundation
import DroidLinkCore
import SwiftUI

public struct PairingView: View {
    @EnvironmentObject private var manager: IOSConnectionManager
    @Environment(\.dismiss) private var dismiss

    @State private var selectedMode: PairingMode = .qr
    @State private var manualHost: String = ""
    @State private var manualPort: String = "\(DroidLinkPorts.wsPort)"
    @State private var pinCode: String = ""
    @State private var friendlyLabel: String = ""
    @State private var selectedPreset: MacLocationPreset = .home
    @State private var qrScanError: String?

    private enum PairingMode: String, CaseIterable {
        case qr = "Scan QR"
        case pin = "6-Digit PIN"
        case profiles = "Saved Macs"
    }

    public init() {}

    public var body: some View {
        VStack(spacing: 16) {
            Picker("Pairing Mode", selection: $selectedMode) {
                ForEach(PairingMode.allCases, id: \.self) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)

            pairingStatusBanner

            switch selectedMode {
            case .qr:
                qrScannerSection
            case .pin:
                pinPairingSection
            case .profiles:
                savedProfilesSection
            }
        }
        .navigationTitle("Pair with Mac")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Done") { dismiss() }
            }
        }
        .onChange(of: manager.pairingStatus) { status in
            if case .paired = status {
                dismiss()
            }
        }
    }

    @ViewBuilder
    private var pairingStatusBanner: some View {
        switch manager.pairingStatus {
        case .idle:
            EmptyView()
        case .connecting(let msg):
            StatusPillView(text: msg, color: DroidLinkTheme.amber, icon: "arrow.triangle.2.circlepath")
        case .awaitingApproval(let macName, let sas):
            DroidLinkCard(padding: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Approve on \(macName)")
                        .font(.headline)
                    Text("Verify SAS code matches your Mac: \(sas)")
                        .font(.title3.monospacedDigit().weight(.bold))
                        .foregroundStyle(DroidLinkTheme.cobalt)
                }
            }
            .padding(.horizontal)
        case .paired(let profile):
            StatusPillView(text: "Paired with \(profile.friendlyLabel)", color: DroidLinkTheme.emerald, icon: "checkmark.circle.fill")
        case .failed(let reason):
            StatusPillView(text: reason, color: DroidLinkTheme.crimson, icon: "exclamationmark.triangle.fill")
                .padding(.horizontal)
        }
    }

    private var qrScannerSection: some View {
        ScrollView {
            VStack(spacing: 16) {
                profilePresetInputs

                QRCodeCameraScannerView { scanned in
                    manager.pairUsingQRString(scanned, friendlyLabel: friendlyLabel, preset: selectedPreset)
                } onError: { err in
                    qrScanError = err
                }
                .frame(height: 290)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .stroke(DroidLinkTheme.cobalt.opacity(0.6), lineWidth: 2)
                )
                .padding(.horizontal)

                if let qrScanError {
                    Text(qrScanError)
                        .font(.caption)
                        .foregroundStyle(DroidLinkTheme.crimson)
                        .padding(.horizontal)
                } else {
                    Text("Point your iPhone camera at the QR code in DroidLink on your Mac (supports dl2:// and droidlink://pair).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal)
                }
            }
        }
    }

    private var pinPairingSection: some View {
        Form {
            Section("Mac Profile") {
                TextField("Label (e.g. Home MacBook Pro)", text: $friendlyLabel)
                Picker("Location", selection: $selectedPreset) {
                    ForEach(MacLocationPreset.allCases) { preset in
                        Label(preset.rawValue, systemImage: preset.systemImage).tag(preset)
                    }
                }
            }

            if !manager.discoveredMacs.isEmpty {
                Section("Nearby Macs (Bonjour)") {
                    ForEach(manager.discoveredMacs) { mac in
                        Button {
                            manualHost = mac.host
                            manualPort = "\(mac.port)"
                            if friendlyLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { friendlyLabel = mac.name }
                        } label: {
                            HStack {
                                Image(systemName: "desktopcomputer")
                                    .foregroundStyle(DroidLinkTheme.cobalt)
                                VStack(alignment: .leading) {
                                    Text(mac.name).font(.body.weight(.medium))
                                    Text(mac.host).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }

            Section("Manual IP & 6-Digit PIN") {
                TextField("Mac IP or hostname.local", text: $manualHost)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                TextField("Port (47921)", text: $manualPort)
                    .keyboardType(.numberPad)
                TextField("6-Digit PIN", text: $pinCode)
                    .keyboardType(.numberPad)
            }

            Section {
                Button {
                    let port = UInt16(manualPort) ?? DroidLinkPorts.wsPort
                    manager.pairUsingPIN(
                        host: manualHost,
                        port: port,
                        pinCode: pinCode,
                        macName: friendlyLabel,
                        friendlyLabel: friendlyLabel,
                        preset: selectedPreset
                    )
                } label: {
                    Label("Pair with PIN", systemImage: "lock.shield.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(DroidLinkTheme.cobalt)
            }
        }
    }

    private var savedProfilesSection: some View {
        List {
            if manager.profiles.isEmpty {
                Text("No Macs paired yet. Scan a QR code or enter a 6-digit PIN to pair your Home or Office Mac.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(manager.profiles) { profile in
                    HStack {
                        Image(systemName: profile.locationPreset.systemImage)
                            .foregroundStyle(DroidLinkTheme.cobalt)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(profile.friendlyLabel).font(.headline)
                                if profile.isDefault {
                                    StatusPillView(text: "Active", color: DroidLinkTheme.emerald)
                                }
                            }
                            Text(profile.primaryHost ?? "mDNS discovery")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text("SHA-256: \(String(profile.pinnedCertFingerprint.prefix(16)).uppercased())...")
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Use") {
                            manager.switchActiveMac(profile)
                            dismiss()
                        }
                        .buttonStyle(.bordered)
                    }
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            manager.removeProfile(deviceId: profile.deviceId)
                        } label: {
                            Label("Unpair", systemImage: "trash")
                        }
                    }
                }
            }
        }
    }

    private var profilePresetInputs: some View {
        DroidLinkCard(padding: 12) {
            VStack(spacing: 10) {
                TextField("Mac Name (optional)", text: $friendlyLabel)
                    .textFieldStyle(.roundedBorder)
                Picker("Preset", selection: $selectedPreset) {
                    ForEach(MacLocationPreset.allCases) { preset in
                        Text(preset.rawValue).tag(preset)
                    }
                }
                .pickerStyle(.segmented)
            }
        }
        .padding(.horizontal)
    }
}

/// Native AVFoundation QR code scanner UIViewControllerRepresentable for `dl2://` and `droidlink://pair` codes.
private struct QRCodeCameraScannerView: UIViewControllerRepresentable {
    let onCodeScanned: (String) -> Void
    let onError: (String) -> Void

    func makeUIViewController(context: Context) -> QRScannerViewController {
        let vc = QRScannerViewController()
        vc.onCodeScanned = onCodeScanned
        vc.onError = onError
        return vc
    }

    func updateUIViewController(_ uiViewController: QRScannerViewController, context: Context) {}
}

private final class QRScannerViewController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    var onCodeScanned: ((String) -> Void)?
    var onError: ((String) -> Void)?

    private nonisolated(unsafe) let session = AVCaptureSession()
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private var hasDelivered = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        configureCamera()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if session.isRunning {
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                self?.session.stopRunning()
            }
        }
    }

    private func configureCamera() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            startSession()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                DispatchQueue.main.async {
                    if granted { self?.startSession() } else { self?.onError?("Camera permission is required to scan QR codes.") }
                }
            }
        default:
            onError?("Camera access denied. Enable Camera in Settings or use 6-Digit PIN pairing.")
        }
    }

    private func startSession() {
        guard let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else {
            onError?("Camera unavailable on this device. Use 6-Digit PIN pairing.")
            return
        }
        session.addInput(input)

        let metadataOutput = AVCaptureMetadataOutput()
        guard session.canAddOutput(metadataOutput) else { return }
        session.addOutput(metadataOutput)
        metadataOutput.setMetadataObjectsDelegate(self, queue: .main)
        metadataOutput.metadataObjectTypes = [.qr]

        let preview = AVCaptureVideoPreviewLayer(session: session)
        preview.videoGravity = .resizeAspectFill
        preview.frame = view.bounds
        view.layer.addSublayer(preview)
        self.previewLayer = preview

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.session.startRunning()
        }
    }

    func metadataOutput(
        _ output: AVCaptureMetadataOutput,
        didOutput metadataObjects: [AVMetadataObject],
        from connection: AVCaptureConnection
    ) {
        guard !hasDelivered,
              let readable = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
              let value = readable.stringValue,
              (value.hasPrefix("dl2://") || value.hasPrefix("droidlink://pair")) else {
            return
        }
        hasDelivered = true
        session.stopRunning()
        onCodeScanned?(value)
    }
}
