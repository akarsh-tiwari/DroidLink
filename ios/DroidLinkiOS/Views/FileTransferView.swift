// Built with DroidLink by Vaibhav Tripathi.

import DroidLinkCore
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

public struct FileTransferView: View {
    @EnvironmentObject private var manager: IOSConnectionManager
    @State private var showingFileImporter = false
    @State private var selectedPhotoItems: [PhotosPickerItem] = []

    public init() {}

    public var body: some View {
        List {
            Section {
                HStack(spacing: 12) {
                    Button {
                        showingFileImporter = true
                    } label: {
                        Label("Send Files", systemImage: "doc.badge.arrow.up.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(DroidLinkTheme.cobalt)
                    .disabled(!manager.isConnected)

                    PhotosPicker(
                        selection: $selectedPhotoItems,
                        maxSelectionCount: 10,
                        matching: .any(of: [.images, .videos])
                    ) {
                        Label("Send Photos", systemImage: "photo.badge.arrow.down.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(!manager.isConnected)
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
            }

            if !manager.offlineQueueEntries.isEmpty {
                Section {
                    ForEach(manager.offlineQueueEntries) { entry in
                        HStack {
                            Image(systemName: "clock.arrow.circlepath")
                                .foregroundStyle(DroidLinkTheme.amber)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.kind.rawValue.replacingOccurrences(of: "_", with: " ").capitalized)
                                    .font(.subheadline.weight(.semibold))
                                Text("SHA-256: \(String(entry.sha256Hex.prefix(12))) • \(ByteFormatting.format(entry.payloadSizeBytes))")
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            StatusPillView(text: entry.status.rawValue.capitalized, color: DroidLinkTheme.amber)
                        }
                    }
                    Button {
                        manager.flushOfflineQueue()
                    } label: {
                        Label("Flush Queued Items Now", systemImage: "paperplane.fill")
                    }
                    .disabled(!manager.isConnected)
                } header: {
                    Text("Offline Queue (\(manager.pendingOfflineQueueCount))")
                }
            }

            Section("Transfer History & Active Streams") {
                if manager.transferClient.history.isEmpty {
                    VStack(alignment: .center, spacing: 8) {
                        Image(systemName: "arrow.up.arrow.down.circle")
                            .font(.largeTitle)
                            .foregroundStyle(.secondary)
                        Text("No transfers yet")
                            .font(.headline)
                        Text("Files over 5 MB stream over 4–6 parallel mTLS TCP channels with per-chunk SHA-256 resume.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
                } else {
                    ForEach(manager.transferClient.history) { record in
                        TransferRecordRow(record: record)
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) {
                                    manager.transferClient.deleteHistoryRecord(transferId: record.transferId)
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                            }
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(DroidLinkTheme.canvas.ignoresSafeArea())
        .searchable(text: $manager.transferClient.searchQuery, prompt: "Search files or Macs")
        .navigationTitle("Files & Sync")
        .fileImporter(
            isPresented: $showingFileImporter,
            allowedContentTypes: [.item],
            allowsMultipleSelection: true
        ) { result in
            if case .success(let urls) = result {
                sendPickedURLs(urls)
            }
        }
        .onChange(of: selectedPhotoItems) { items in
            guard !items.isEmpty else { return }
            let picked = items
            selectedPhotoItems = []
            Task { await sendPickedPhotos(picked) }
        }
    }

    private func sendPickedURLs(_ urls: [URL]) {
        guard let profile = manager.activeProfile, let host = manager.connectedHost else { return }
        let stagingDir = FileManager.default.temporaryDirectory.appendingPathComponent("dl_outbound", isDirectory: true)
        try? FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)

        for url in urls {
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            let staged = stagingDir.appendingPathComponent("\(UUID().uuidString)_\(DroidLinkValidation.sanitizeFileName(url.lastPathComponent))")
            if (try? FileManager.default.copyItem(at: url, to: staged)) != nil {
                let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
                manager.transferClient.sendFile(
                    fileURL: staged,
                    mimeType: mime,
                    peerDeviceId: profile.deviceId,
                    peerName: profile.friendlyLabel,
                    peerHost: host,
                    peerFingerprint: profile.pinnedCertFingerprint,
                    dataPort: profile.chunkedPort
                )
            }
        }
    }

    private func sendPickedPhotos(_ items: [PhotosPickerItem]) async {
        guard let profile = manager.activeProfile, let host = manager.connectedHost else { return }
        let stagingDir = FileManager.default.temporaryDirectory.appendingPathComponent("dl_photos_out", isDirectory: true)
        try? FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)

        for item in items {
            if let data = try? await item.loadTransferable(type: Data.self) {
                let ext = item.supportedContentTypes.first?.preferredFilenameExtension ?? "jpg"
                let mime = item.supportedContentTypes.first?.preferredMIMEType ?? "image/jpeg"
                let fileName = "IMG_\(Int(Date().timeIntervalSince1970))_\(Int.random(in: 100...999)).\(ext)"
                let fileURL = stagingDir.appendingPathComponent(fileName)
                if (try? data.write(to: fileURL, options: .atomic)) != nil {
                    manager.transferClient.sendFile(
                        fileURL: fileURL,
                        mimeType: mime,
                        peerDeviceId: profile.deviceId,
                        peerName: profile.friendlyLabel,
                        peerHost: host,
                        peerFingerprint: profile.pinnedCertFingerprint,
                        dataPort: profile.chunkedPort
                    )
                }
            }
        }
    }
}

private struct TransferRecordRow: View {
    @EnvironmentObject private var manager: IOSConnectionManager
    let record: TransferHistoryRecord

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: record.direction == TransferDirection.outbound.rawValue ? "arrow.up.circle.fill" : "arrow.down.circle.fill")
                    .foregroundStyle(record.direction == TransferDirection.outbound.rawValue ? DroidLinkTheme.cobalt : DroidLinkTheme.emerald)
                VStack(alignment: .leading, spacing: 2) {
                    Text(record.fileName)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Text("\(record.peerName) • \(ByteFormatting.format(record.totalBytes)) • \(record.parallelStreams)x streams")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                statusBadge
            }

            if record.status == .running || record.status == .paused || record.status == .queued {
                ProgressView(value: record.progressFraction)
                    .tint(record.status == .paused ? DroidLinkTheme.amber : DroidLinkTheme.cobalt)

                HStack {
                    Text("\(record.verifiedChunks)/\(record.totalChunks) chunks • \(ByteFormatting.formatSpeed(record.speedBytesPerSec)) • ETA \(ByteFormatting.formatDuration(seconds: record.etaSeconds))")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Spacer()
                    if record.status == .running {
                        Button("Pause") {
                            manager.transferClient.pauseTransfer(transferId: record.transferId)
                        }
                        .font(.caption.weight(.semibold))
                    } else if record.status == .paused || record.status == .failed,
                              let profile = manager.activeProfile,
                              let host = manager.connectedHost {
                        Button("Resume") {
                            manager.transferClient.sendFile(
                                fileURL: URL(fileURLWithPath: record.localPath),
                                mimeType: record.mimeType,
                                peerDeviceId: profile.deviceId,
                                peerName: profile.friendlyLabel,
                                peerHost: host,
                                peerFingerprint: profile.pinnedCertFingerprint,
                                dataPort: profile.chunkedPort,
                                existingTransferId: record.transferId
                            )
                        }
                        .font(.caption.weight(.semibold))
                    }
                }
            } else if let err = record.errorMessage, record.status == .failed {
                Text(err)
                    .font(.caption2)
                    .foregroundStyle(DroidLinkTheme.crimson)
            } else if record.status == .completed,
                      record.direction == TransferDirection.inbound.rawValue,
                      FileManager.default.fileExists(atPath: record.localPath) {
                ShareLink(item: URL(fileURLWithPath: record.localPath)) {
                    Label("Open / Share Received File", systemImage: "square.and.arrow.up")
                        .font(.caption.weight(.semibold))
                }
            }
        }
        .padding(.vertical, 4)
    }

    private var statusBadge: some View {
        let color: Color = {
            switch record.status {
            case .completed: return DroidLinkTheme.emerald
            case .running, .queued: return DroidLinkTheme.cobalt
            case .paused: return DroidLinkTheme.amber
            case .failed, .cancelled: return DroidLinkTheme.crimson
            }
        }()
        return StatusPillView(text: record.status.rawValue.capitalized, color: color)
    }
}
