import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Thread-safe Sendable container for attachments extracted asynchronously by `NSItemProvider`.
private final class AttachmentBox: @unchecked Sendable {
    private let lock = NSLock()
    private var filePaths: [String] = []
    private var sharedURL: String?
    private var sharedText: String?

    func appendFile(_ path: String) {
        lock.lock(); filePaths.append(path); lock.unlock()
    }
    func setURL(_ url: String) {
        lock.lock(); sharedURL = url; lock.unlock()
    }
    func setTextIfEmpty(_ text: String) {
        lock.lock(); if sharedText == nil { sharedText = text }; lock.unlock()
    }
    func setText(_ text: String) {
        lock.lock(); sharedText = text; lock.unlock()
    }
    func snapshot() -> (files: [String], url: String?, text: String?) {
        lock.lock(); defer { lock.unlock() }
        return (filePaths, sharedURL, sharedText)
    }
}

@MainActor
private final class ShareSelectionModel: ObservableObject {
    @Published var selectedId: String?
}

/// Native macOS Share Extension (`Finder → Right Click → Share → DroidLink → Select Android Device`).
/// Supports Photos, Videos, Documents, PDFs, Web URLs, and Text.
@objc(ShareViewController)
final class ShareViewController: NSViewController {

    private let attachmentsBox = AttachmentBox()
    private let attachmentGroup = DispatchGroup()
    private let selectionModel = ShareSelectionModel()

    override var nibName: NSNib.Name? { nil }

    override func loadView() {
        let devices = ShareExtensionIPC.readConnectedDevices()
        let rootView = ShareSheetExtensionView(
            model: selectionModel,
            devices: devices,
            onSend: { [weak self] selectedDeviceId in
                self?.completeShare(targetDeviceId: selectedDeviceId)
            },
            onCancel: { [weak self] in
                self?.cancelShare()
            }
        )
        let host = NSHostingView(rootView: rootView)
        host.frame = NSRect(x: 0, y: 0, width: 420, height: 260)
        self.view = host
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        extractAttachments()
    }

    private func extractAttachments() {
        guard let items = extensionContext?.inputItems as? [NSExtensionItem] else { return }
        let box = attachmentsBox
        let group = attachmentGroup

        for item in items {
            if let plain = item.attributedContentText?.string, !plain.isEmpty {
                box.setTextIfEmpty(plain)
            }
            for provider in item.attachments ?? [] {
                if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                    group.enter()
                    provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { data, _ in
                        defer { group.leave() }
                        if let url = data as? URL, url.isFileURL {
                            if let staged = ShareViewController.stageFileIfNeeded(url) {
                                box.appendFile(staged.path)
                            }
                        } else if let rawData = data as? Data,
                                  let url = URL(dataRepresentation: rawData, relativeTo: nil), url.isFileURL,
                                  let staged = ShareViewController.stageFileIfNeeded(url) {
                            box.appendFile(staged.path)
                        }
                    }
                } else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                    group.enter()
                    provider.loadItem(forTypeIdentifier: UTType.url.identifier, options: nil) { data, _ in
                        defer { group.leave() }
                        if let url = data as? URL, !url.isFileURL {
                            box.setURL(url.absoluteString)
                        }
                    }
                } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                    group.enter()
                    provider.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) { data, _ in
                        defer { group.leave() }
                        if let text = data as? String, !text.isEmpty {
                            box.setText(text)
                        }
                    }
                }
            }
        }
    }

    nonisolated private static func stageFileIfNeeded(_ source: URL) -> URL? {
        let spool = ShareExtensionIPC.spoolDirectory.appendingPathComponent("Staging-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: spool, withIntermediateDirectories: true)
        let dest = spool.appendingPathComponent(source.lastPathComponent)
        do {
            try FileManager.default.copyItem(at: source, to: dest)
            return dest
        } catch {
            return source
        }
    }

    private func completeShare(targetDeviceId: String?) {
        let box = attachmentsBox
        attachmentGroup.notify(queue: .main) { [weak self] in
            let snap = box.snapshot()
            let job = ShareExtensionIPC.QueuedShareJob(
                jobId: UUID().uuidString,
                targetDeviceId: targetDeviceId,
                filePaths: snap.files,
                sharedURL: snap.url,
                sharedText: snap.text,
                createdAt: Date()
            )
            try? ShareExtensionIPC.enqueueJob(job)
            self?.extensionContext?.completeRequest(returningItems: [], completionHandler: nil)
        }
    }

    private func cancelShare() {
        let cancelError = NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError, userInfo: nil)
        extensionContext?.cancelRequest(withError: cancelError)
    }
}

private struct ShareSheetExtensionView: View {
    @ObservedObject var model: ShareSelectionModel
    let devices: [ShareExtensionIPC.ConnectedDeviceSnapshot]
    let onSend: (String?) -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "iphone.gen3.radiowaves.left.and.right")
                    .font(.title2)
                    .foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Send via DroidLink").font(.headline)
                    Text("Select your Android device").font(.caption).foregroundStyle(.secondary)
                }
            }

            Divider()

            if devices.isEmpty {
                Text("No connected Android phone detected right now. Your item will be queued and sent as soon as DroidLink connects.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                Picker("Android Device", selection: Binding(
                    get: { model.selectedId ?? devices.first?.id ?? "" },
                    set: { model.selectedId = $0 }
                )) {
                    ForEach(devices) { dev in
                        Text("\(dev.name) (\(dev.transport))").tag(dev.id)
                    }
                }
                .pickerStyle(.radioGroup)
            }

            Spacer()

            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Send to Android") {
                    onSend(model.selectedId ?? devices.first?.id)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 420, height: 240)
    }
}
