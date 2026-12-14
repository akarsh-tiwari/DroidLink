// Built with DroidLink by Vaibhav Tripathi.

import DroidLinkCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Native iOS Share Extension ("Send via DroidLink") accepting files, images, videos, URLs, and text
/// from the iOS Share Sheet and spooling them into the shared App Group container for `DroidLinkiOS`.
@objc(ShareViewController)
public final class ShareViewController: UIViewController {
    private let profileStore = MacHostProfileStore(appGroupIdentifier: DroidLinkAppMetadata.iosAppGroupIdentifier)
    private let shareIPC = AppGroupShareIPC(appGroupIdentifier: DroidLinkAppMetadata.iosAppGroupIdentifier)

    public override func viewDidLoad() {
        super.viewDidLoad()
        let profiles = profileStore.allProfiles()
        let rootView = ShareSheetView(
            profiles: profiles,
            onSend: { [weak self] selectedProfile in
                self?.processExtensionItems(targetMacDeviceId: selectedProfile?.deviceId)
            },
            onCancel: { [weak self] in
                self?.extensionContext?.cancelRequest(
                    withError: NSError(domain: "DroidLink.ShareExtension", code: 0, userInfo: [NSLocalizedDescriptionKey: "Cancelled by user"])
                )
            }
        )

        let host = UIHostingController(rootView: rootView)
        addChild(host)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
        host.didMove(toParent: self)
    }

    private func processExtensionItems(targetMacDeviceId: String?) {
        guard let items = extensionContext?.inputItems as? [NSExtensionItem] else {
            finishExtension()
            return
        }
        let providers = items.flatMap { $0.attachments ?? [] }
        guard !providers.isEmpty else {
            finishExtension()
            return
        }

        Task {
            for provider in providers {
                if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                    if let url = await loadURL(from: provider, typeIdentifier: UTType.fileURL.identifier) {
                        let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
                        _ = try? shareIPC.enqueueFile(
                            sourceURL: url,
                            suggestedName: url.lastPathComponent,
                            mimeType: mime,
                            targetMacDeviceId: targetMacDeviceId
                        )
                    }
                } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                    if let url = await loadFileRepresentation(from: provider, typeIdentifier: UTType.image.identifier) {
                        _ = try? shareIPC.enqueueFile(
                            sourceURL: url,
                            suggestedName: url.lastPathComponent,
                            mimeType: "image/jpeg",
                            targetMacDeviceId: targetMacDeviceId
                        )
                    }
                } else if provider.hasItemConformingToTypeIdentifier(UTType.movie.identifier) {
                    if let url = await loadFileRepresentation(from: provider, typeIdentifier: UTType.movie.identifier) {
                        _ = try? shareIPC.enqueueFile(
                            sourceURL: url,
                            suggestedName: url.lastPathComponent,
                            mimeType: "video/mp4",
                            targetMacDeviceId: targetMacDeviceId
                        )
                    }
                } else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                    if let url = await loadURL(from: provider, typeIdentifier: UTType.url.identifier) {
                        _ = try? shareIPC.enqueueURL(url.absoluteString, targetMacDeviceId: targetMacDeviceId)
                    }
                } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                    if let text = await loadText(from: provider) {
                        _ = try? shareIPC.enqueueText(text, targetMacDeviceId: targetMacDeviceId)
                    }
                }
            }
            await MainActor.run {
                self.openContainingAppIfPossible()
                self.finishExtension()
            }
        }
    }

    private func loadURL(from provider: NSItemProvider, typeIdentifier: String) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: typeIdentifier, options: nil) { item, _ in
                if let url = item as? URL {
                    continuation.resume(returning: url)
                } else if let str = item as? String, let url = URL(string: str) {
                    continuation.resume(returning: url)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private func loadFileRepresentation(from provider: NSItemProvider, typeIdentifier: String) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadFileRepresentation(forTypeIdentifier: typeIdentifier) { url, _ in
                guard let url else {
                    continuation.resume(returning: nil)
                    return
                }
                let tempCopy = FileManager.default.temporaryDirectory
                    .appendingPathComponent("\(UUID().uuidString)_\(DroidLinkValidation.sanitizeFileName(url.lastPathComponent))")
                do {
                    try FileManager.default.copyItem(at: url, to: tempCopy)
                    continuation.resume(returning: tempCopy)
                } catch {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private func loadText(from provider: NSItemProvider) async -> String? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) { item, _ in
                continuation.resume(returning: item as? String)
            }
        }
    }

    private func openContainingAppIfPossible() {
        guard let url = URL(string: "droidlink-ios://share-drain") else { return }
        var responder: UIResponder? = self
        let selector = NSSelectorFromString("openURL:")
        while let current = responder {
            if current.responds(to: selector) {
                current.perform(selector, with: url)
                break
            }
            responder = current.next
        }
    }

    private func finishExtension() {
        extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
    }
}

private struct ShareSheetView: View {
    let profiles: [MacHostProfile]
    let onSend: (MacHostProfile?) -> Void
    let onCancel: () -> Void

    @State private var selectedProfileId: String?

    init(
        profiles: [MacHostProfile],
        onSend: @escaping (MacHostProfile?) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.profiles = profiles
        self.onSend = onSend
        self.onCancel = onCancel
        _selectedProfileId = State(initialValue: profiles.first(where: \.isDefault)?.deviceId ?? profiles.first?.deviceId)
    }

    var body: some View {
        NavigationStack {
            List {
                Section("Destination Mac") {
                    if profiles.isEmpty {
                        Text("Pair a Mac inside DroidLink first to send files directly.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(profiles) { profile in
                            Button {
                                selectedProfileId = profile.deviceId
                            } label: {
                                HStack {
                                    Image(systemName: profile.locationPreset.systemImage)
                                        .foregroundStyle(Color(red: 0.15, green: 0.39, blue: 0.92))
                                    VStack(alignment: .leading) {
                                        Text(profile.friendlyLabel)
                                            .font(.headline)
                                            .foregroundStyle(.primary)
                                        Text(profile.primaryHost ?? "Bonjour mDNS")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if selectedProfileId == profile.deviceId {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundStyle(Color(red: 0.06, green: 0.73, blue: 0.51))
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Send via DroidLink")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onCancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Send") {
                        let chosen = profiles.first { $0.deviceId == selectedProfileId } ?? profiles.first
                        onSend(chosen)
                    }
                    .disabled(profiles.isEmpty)
                }
            }
        }
    }
}
