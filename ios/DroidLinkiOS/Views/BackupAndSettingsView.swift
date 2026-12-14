// Built with DroidLink by Vaibhav Tripathi.

import DroidLinkCore
import Photos
import SwiftUI

public struct BackupAndSettingsView: View {
    @EnvironmentObject private var manager: IOSConnectionManager
    public let onOpenPairing: () -> Void

    public init(onOpenPairing: @escaping () -> Void) {
        self.onOpenPairing = onOpenPairing
    }

    public var body: some View {
        Form {
            Section("Scheduled Photo Backup (Wi-Fi + Charging)") {
                Toggle("Enable Overnight Auto-Backup", isOn: Binding(
                    get: { manager.photoBackup.config.enabled },
                    set: { enabled in
                        var cfg = manager.photoBackup.config
                        cfg = ScheduledBackupConfigPayload(
                            enabled: enabled,
                            windowStartHour: cfg.windowStartHour,
                            windowStartMinute: cfg.windowStartMinute,
                            windowEndHour: cfg.windowEndHour,
                            windowEndMinute: cfg.windowEndMinute,
                            wifiOnly: cfg.wifiOnly,
                            requiresCharging: cfg.requiresCharging,
                            includePhotos: cfg.includePhotos,
                            includeFolders: false
                        )
                        manager.photoBackup.saveConfig(cfg)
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

            Section("Multi-Mac Pairing & Security") {
                LabeledContent("Local mTLS Fingerprint") {
                    Text(manager.localFingerprintShort.isEmpty ? "Generating..." : "\(manager.localFingerprintShort)...")
                        .font(.caption.monospaced())
                }
                LabeledContent("Paired Macs") {
                    Text("\(manager.profiles.count)")
                }
                Button("Manage Paired Macs (Home / Office)") {
                    onOpenPairing()
                }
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
                LabeledContent("Version", value: DroidLinkAppMetadata.appVersion)
                LabeledContent("Wire Protocol", value: "v\(DroidLinkAppMetadata.protocolVersion)")
                Text(DroidLinkAppMetadata.attributionLine)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Backup & Settings")
    }
}
