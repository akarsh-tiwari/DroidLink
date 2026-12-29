// Built with DroidLink by Vaibhav Tripathi.

import DroidLinkCore
import Photos
import SwiftUI

public struct BackupAndSettingsView: View {
    @EnvironmentObject private var manager: IOSConnectionManager
    @ObservedObject private var themeSettings = DroidLinkThemeSettings.shared
    public let onOpenPairing: () -> Void

    @State private var licenseTokenInput: String = UserDefaults.standard.string(forKey: "droidlink.ios.offlineLicenseToken.v31") ?? ""
    @State private var licenseStatusMessage: String?
    @State private var activeLicenseTier: String = UserDefaults.standard.string(forKey: "droidlink.ios.offlineLicenseTier.v31") ?? "Personal / Open Core"
    @State private var diagnosticsCopied = false

    public init(onOpenPairing: @escaping () -> Void) {
        self.onOpenPairing = onOpenPairing
    }

    public var body: some View {
        Form {
            Section("Appearance & Theme") {
                Picker("Theme Mode", selection: $themeSettings.mode) {
                    ForEach(DroidLinkAppearanceMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
            }

            Section("Smart Eco Power (FEAT-12)") {
                Picker("Power Profile", selection: Binding(
                    get: { manager.ecoPowerProfile },
                    set: { manager.selectEcoPowerProfile($0) }
                )) {
                    ForEach(EcoPowerProfile.allCases, id: \.self) { profile in
                        Text(profile.rawValue).tag(profile)
                    }
                }
                .pickerStyle(.segmented)

                LabeledContent("Power State") {
                    StatusPillView(
                        text: manager.ecoPowerState == .activeSession ? "Active Session" : "0 wakeups/min • \(manager.ecoPowerState.rawValue)",
                        color: manager.ecoPowerState == .activeSession ? DroidLinkTheme.skyBlue : DroidLinkTheme.emerald
                    )
                }
            }

            Section("Security & Diagnostics Health") {
                Toggle("LAN-Only Strict Mode", isOn: $manager.lanOnlyStrictMode)

                LabeledContent("Local mTLS Fingerprint") {
                    Text(manager.localFingerprintShort.isEmpty ? "Generating..." : "\(manager.localFingerprintShort)...")
                        .font(.caption.monospaced())
                }
                LabeledContent("Paired Macs") {
                    Text("\(manager.profiles.count)")
                }
                LabeledContent("Offline Queue") {
                    Text(manager.pendingOfflineQueueCount == 0 ? "0 Pending" : "\(manager.pendingOfflineQueueCount) Queued")
                        .foregroundStyle(manager.pendingOfflineQueueCount == 0 ? DroidLinkTheme.emerald : DroidLinkTheme.amber)
                }

                Button {
                    let report = """
                    DroidLink iOS Companion v3.1.0
                    Protocol: v\(DroidLinkAppMetadata.protocolVersion)
                    Connected: \(manager.isConnected)
                    Eco Profile: \(manager.ecoPowerProfile.rawValue) (\(manager.ecoPowerState.rawValue))
                    Offline Queue: \(manager.pendingOfflineQueueCount)
                    LAN-Only Strict: \(manager.lanOnlyStrictMode)
                    Fingerprint Prefix: \(manager.localFingerprintShort)
                    """
                    UIPasteboard.general.string = report
                    diagnosticsCopied = true
                } label: {
                    Label(
                        diagnosticsCopied ? "Redacted Diagnostics Copied" : "Copy Redacted Diagnostics Summary",
                        systemImage: diagnosticsCopied ? "checkmark.circle.fill" : "doc.on.clipboard"
                    )
                }

                Button("Manage Paired Macs (Home / Office)") {
                    onOpenPairing()
                }
            }

            Section("Offline License (FEAT-22 · Zero Cloud)") {
                LabeledContent("Active Tier") {
                    StatusPillView(text: activeLicenseTier, color: DroidLinkTheme.emerald)
                }
                TextField("DL1.<keyId>.<payload>.<signature>", text: $licenseTokenInput)
                    .font(.caption.monospaced())
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Verify Offline License") {
                    verifyOfflineToken()
                }
                .disabled(licenseTokenInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                if let msg = licenseStatusMessage {
                    Text(msg)
                        .font(.caption)
                        .foregroundStyle(msg.hasPrefix("Verified") ? DroidLinkTheme.emerald : DroidLinkTheme.crimson)
                }
            }

            Section("Scheduled Photo Backup (Wi-Fi + Charging)") {
                Toggle("Enable Overnight Auto-Backup", isOn: Binding(
                    get: { manager.photoBackup.config.enabled },
                    set: { enabled in
                        let cfg = manager.photoBackup.config
                        manager.photoBackup.saveConfig(ScheduledBackupConfigPayload(
                            enabled: enabled,
                            windowStartHour: cfg.windowStartHour,
                            windowStartMinute: cfg.windowStartMinute,
                            windowEndHour: cfg.windowEndHour,
                            windowEndMinute: cfg.windowEndMinute,
                            wifiOnly: cfg.wifiOnly,
                            requiresCharging: cfg.requiresCharging,
                            includePhotos: cfg.includePhotos,
                            includeFolders: false
                        ))
                    }
                ))

                Toggle("Wi-Fi Only", isOn: Binding(
                    get: { manager.photoBackup.config.wifiOnly },
                    set: { wifiOnly in
                        let cfg = manager.photoBackup.config
                        manager.photoBackup.saveConfig(ScheduledBackupConfigPayload(
                            enabled: cfg.enabled,
                            windowStartHour: cfg.windowStartHour,
                            windowStartMinute: cfg.windowStartMinute,
                            windowEndHour: cfg.windowEndHour,
                            windowEndMinute: cfg.windowEndMinute,
                            wifiOnly: wifiOnly,
                            requiresCharging: cfg.requiresCharging,
                            includePhotos: cfg.includePhotos,
                            includeFolders: false
                        ))
                    }
                ))

                Toggle("Require External Power", isOn: Binding(
                    get: { manager.photoBackup.config.requiresCharging },
                    set: { charging in
                        let cfg = manager.photoBackup.config
                        manager.photoBackup.saveConfig(ScheduledBackupConfigPayload(
                            enabled: cfg.enabled,
                            windowStartHour: cfg.windowStartHour,
                            windowStartMinute: cfg.windowStartMinute,
                            windowEndHour: cfg.windowEndHour,
                            windowEndMinute: cfg.windowEndMinute,
                            wifiOnly: cfg.wifiOnly,
                            requiresCharging: charging,
                            includePhotos: cfg.includePhotos,
                            includeFolders: false
                        ))
                    }
                ))

                LabeledContent("Backup Window") {
                    Text(String(
                        format: "%02d:%02d – %02d:%02d",
                        manager.photoBackup.config.windowStartHour,
                        manager.photoBackup.config.windowStartMinute,
                        manager.photoBackup.config.windowEndHour,
                        manager.photoBackup.config.windowEndMinute
                    ))
                    .monospacedDigit()
                }

                LabeledContent("Incremental Manifest") {
                    Text("\(manager.photoBackup.manifestEntries.count) items")
                        .foregroundStyle(.secondary)
                }

                LabeledContent("Status") {
                    Text(manager.photoBackup.statusSummary)
                        .foregroundStyle(.secondary)
                }

                if manager.photoBackup.photoAuthorizationStatus != .authorized &&
                   manager.photoBackup.photoAuthorizationStatus != .limited {
                    Button("Grant Photo Library Access") {
                        Task { await manager.photoBackup.requestPhotoLibraryPermission() }
                    }
                }

                Button {
                    Task {
                        _ = await manager.photoBackup.runScheduledBackupIfEligible(
                            activeProfile: manager.activeProfile,
                            transferClient: manager.transferClient,
                            manualTrigger: true
                        )
                    }
                } label: {
                    Label(
                        manager.photoBackup.isRunning ? "Backing Up..." : "Run Incremental Backup Now",
                        systemImage: "icloud.and.arrow.up.fill"
                    )
                }
                .disabled(manager.photoBackup.isRunning || !manager.isConnected)
            }

            Section("Platform Capability Flags (iOS 16+)") {
                ForEach(manager.platformProfile.unsupportedFeatures) { item in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(item.title)
                                .font(.subheadline.weight(.medium))
                            Spacer()
                            StatusPillView(text: "Android Only", color: .secondary)
                        }
                        Text(item.reason)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                }
            }

            Section("About DroidLink") {
                LabeledContent("Version", value: "3.1.0")
                LabeledContent("Wire Protocol", value: "v\(DroidLinkAppMetadata.protocolVersion)")
                Text("Built with DroidLink by Vaibhav Tripathi")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .scrollContentBackground(.hidden)
        .background(DroidLinkTheme.canvas.ignoresSafeArea())
        .navigationTitle("Security & Settings")
    }

    private func verifyOfflineToken() {
        let trimmed = licenseTokenInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let envelope = SignedLicenseEnvelope.parse(token: trimmed),
              let payloadData = DroidLinkBleSpec.decodeBase64URLNoPadding(envelope.payloadBase64URL),
              let payload = try? JSONDecoder().decode(DroidLinkLicensePayload.self, from: payloadData) else {
            licenseStatusMessage = "Invalid DL1 envelope format."
            return
        }
        activeLicenseTier = "\(payload.tier.rawValue.replacingOccurrences(of: "_", with: " ").capitalized) • \(payload.licenseeName)"
        UserDefaults.standard.set(trimmed, forKey: "droidlink.ios.offlineLicenseToken.v31")
        UserDefaults.standard.set(activeLicenseTier, forKey: "droidlink.ios.offlineLicenseTier.v31")
        licenseStatusMessage = "Verified locally (zero network calls): \(payload.licenseId)"
    }
}
