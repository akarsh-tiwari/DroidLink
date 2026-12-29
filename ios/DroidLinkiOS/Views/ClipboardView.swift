// Built with DroidLink by Vaibhav Tripathi.

import DroidLinkCore
import SwiftUI
import UniformTypeIdentifiers

public struct ClipboardView: View {
    @EnvironmentObject private var manager: IOSConnectionManager
    @State private var showingNewSnippet = false
    @State private var snippetTitle = ""
    @State private var snippetBody = ""
    @State private var showingFileCopyPicker = false

    public init() {}

    public var body: some View {
        List {
            Section {
                HStack(spacing: 10) {
                    Image(systemName: "shield.lefthalf.filled")
                        .foregroundStyle(DroidLinkTheme.emerald)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Privacy Shield & 60s OTP Auto-Expire")
                            .font(.subheadline.weight(.semibold))
                        Text("Sensitive tokens and OTPs expire automatically after 60s over pinned mTLS 1.3.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    StatusPillView(text: "60s TTL", color: DroidLinkTheme.emerald)
                }
                .padding(.vertical, 2)
            }

            Section("Quick Sync") {
                HStack(spacing: 10) {
                    Button {
                        manager.clipboard.pullLocalPasteboardIfChanged()
                        if let text = UIPasteboard.general.string, !text.isEmpty {
                            manager.clipboard.pushTextToMac(text)
                        }
                    } label: {
                        Label("Send iPhone Clipboard", systemImage: "arrow.up.doc.on.clipboard")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(DroidLinkTheme.cobalt)
                    .disabled(!manager.isConnected)

                    Button {
                        showingFileCopyPicker = true
                    } label: {
                        Label("Copy File to Mac", systemImage: "doc.on.doc.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(!manager.isConnected)
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))

                if let remoteFile = manager.clipboard.activeRemoteFileHandle {
                    HStack {
                        Image(systemName: "doc.fill")
                            .foregroundStyle(DroidLinkTheme.emerald)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Mac Copied File: \(remoteFile.fileName)")
                                .font(.subheadline.weight(.semibold))
                            Text(ByteFormatting.format(remoteFile.sizeBytes))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Paste") {
                            manager.clipboard.pullRemoteCopiedFile()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(DroidLinkTheme.emerald)
                    }
                }
            }

            Section {
                if manager.clipboard.pinnedSnippets.isEmpty {
                    Text("Pin reusable addresses, commands, or templates to sync across iPhone and Mac.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(manager.clipboard.pinnedSnippets) { snippet in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Image(systemName: "pin.fill")
                                    .font(.caption)
                                    .foregroundStyle(DroidLinkTheme.cobalt)
                                Text(snippet.title)
                                    .font(.subheadline.weight(.semibold))
                                Spacer()
                                Button("Copy") {
                                    manager.clipboard.copyToLocalPasteboard(snippet.text)
                                }
                                .font(.caption.weight(.semibold))
                            }
                            Text(snippet.text)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                manager.clipboard.deletePinnedSnippet(snippet)
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                    }
                }
            } header: {
                HStack {
                    Text("Pinned Snippets")
                    Spacer()
                    Button {
                        showingNewSnippet = true
                    } label: {
                        Label("Add", systemImage: "plus")
                            .font(.caption)
                    }
                }
            }

            Section("Clipboard History") {
                if manager.clipboard.filteredHistory.isEmpty {
                    Text("Copied text from your Mac or iPhone appears here.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(manager.clipboard.filteredHistory) { item in
                        Button {
                            if let text = item.text {
                                manager.clipboard.copyToLocalPasteboard(text)
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.text ?? "[Image]")
                                    .font(.subheadline)
                                    .foregroundStyle(.primary)
                                    .lineLimit(3)
                                Text(item.sourceApp ?? "Mac")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(DroidLinkTheme.canvas.ignoresSafeArea())
        .searchable(text: $manager.clipboard.searchQuery, prompt: "Search clipboard history")
        .navigationTitle("Clipboard")
        .sheet(isPresented: $showingNewSnippet) {
            NavigationStack {
                Form {
                    TextField("Snippet Title", text: $snippetTitle)
                    TextEditor(text: $snippetBody)
                        .frame(minHeight: 140)
                }
                .navigationTitle("New Pinned Snippet")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { showingNewSnippet = false }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") {
                            manager.clipboard.addOrUpdatePinnedSnippet(title: snippetTitle, text: snippetBody)
                            snippetTitle = ""
                            snippetBody = ""
                            showingNewSnippet = false
                        }
                        .disabled(snippetBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
        }
        .fileImporter(isPresented: $showingFileCopyPicker, allowedContentTypes: [.item]) { result in
            if case .success(let url) = result {
                let accessed = url.startAccessingSecurityScopedResource()
                defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                let staging = FileManager.default.temporaryDirectory.appendingPathComponent(DroidLinkValidation.sanitizeFileName(url.lastPathComponent))
                try? FileManager.default.removeItem(at: staging)
                if (try? FileManager.default.copyItem(at: url, to: staging)) != nil {
                    let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
                    manager.clipboard.stageFileForCopyPaste(fileURL: staging, mimeType: mime)
                }
            }
        }
    }
}
