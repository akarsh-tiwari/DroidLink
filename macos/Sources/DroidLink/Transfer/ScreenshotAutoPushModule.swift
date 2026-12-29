import Foundation
import AppKit
import SwiftUI

public struct ReceivedScreenshotRecord: Identifiable, Equatable, Sendable {
    public var id: String { payload.screenshotId }
    public let deviceId: String
    public let payload: ScreenshotPushPayload
    public let cachedFileURL: URL
    public let receivedAt: Date
}

/// Receives automatic Android screenshot pushes (`screenshot_push`), optionally copies them
/// straight to the macOS clipboard, and presents a quick floating preview toast with
/// "Open", "Copy", and "Save" buttons.
@MainActor
public final class ScreenshotAutoPushModule: ObservableObject, DroidLinkFeatureModule {
    @Published public private(set) var recentScreenshots: [ReceivedScreenshotRecord] = []
    @Published public var enabled: Bool = true
    @Published public var autoCopyToClipboard: Bool = true

    /// Optional hook triggered when the user clicks "Live Text" in the screenshot preview toast (`FEAT-10`).
    public var onExtractText: ((ReceivedScreenshotRecord) -> Void)?

    public let handledTypes: Set<MessageType> = [
        .screenshotPush,
        .screenshotConfig
    ]

    private weak var router: DroidLinkTransportRouter?
    private let cacheDir: URL
    private let enableFloatingToast: Bool
    private var toastPanel: NSPanel?
    private var toastDismissTask: Task<Void, Never>?

    public init(
        router: DroidLinkTransportRouter? = nil,
        cacheDirectory: URL? = nil,
        enableFloatingToast: Bool? = nil
    ) {
        self.router = router
        self.cacheDir = cacheDirectory ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("DroidLinkScreenshots", isDirectory: true)
        self.enableFloatingToast = enableFloatingToast ?? (Bundle.main.bundleURL.pathExtension == "app")
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
    }

    public func attach(router: DroidLinkTransportRouter) {
        self.router = router
    }

    public func updateConfig(enabled: Bool, autoCopyToClipboard: Bool, syncToDeviceId deviceId: String? = nil) {
        self.enabled = enabled
        self.autoCopyToClipboard = autoCopyToClipboard
        Task {
            try? await router?.send(
                type: .screenshotConfig,
                payload: ScreenshotConfigPayload(enabled: enabled, autoCopyToClipboard: autoCopyToClipboard),
                toDeviceId: deviceId
            )
        }
    }

    public func handle(envelope: RawWireEnvelope) async {
        switch envelope.type {
        case .screenshotConfig:
            guard let cfg = try? envelope.decodePayload(ScreenshotConfigPayload.self) else { return }
            self.enabled = cfg.enabled
            self.autoCopyToClipboard = cfg.autoCopyToClipboard

        case .screenshotPush:
            guard enabled,
                  let push = try? envelope.decodePayload(ScreenshotPushPayload.self) else { return }
            let rawB64 = push.imageBase64 ?? push.previewBase64
            guard let b64 = rawB64, let data = Data(base64Encoded: b64) else { return }

            let safeName = push.fileName
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "..", with: "_")
            let cachedURL = cacheDir.appendingPathComponent("\(push.screenshotId)_\(safeName)")
            try? data.write(to: cachedURL, options: [.atomic])

            let record = ReceivedScreenshotRecord(
                deviceId: envelope.deviceId,
                payload: push,
                cachedFileURL: cachedURL,
                receivedAt: Date()
            )
            recentScreenshots.insert(record, at: 0)
            if recentScreenshots.count > 20 {
                recentScreenshots = Array(recentScreenshots.prefix(20))
            }

            if autoCopyToClipboard && push.autoCopyToClipboard {
                copyScreenshotToClipboard(record)
            }

            if enableFloatingToast {
                presentFloatingPreviewToast(record)
            }

        default:
            break
        }
    }

    public func copyScreenshotToClipboard(_ record: ReceivedScreenshotRecord) {
        guard let img = NSImage(contentsOf: record.cachedFileURL) else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects([img])
    }

    public func openScreenshot(_ record: ReceivedScreenshotRecord) {
        NSWorkspace.shared.open(record.cachedFileURL)
    }

    @discardableResult
    public func saveScreenshot(_ record: ReceivedScreenshotRecord, toDirectory directory: URL? = nil) -> URL? {
        let destDir = directory ?? FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)
            .first!.appendingPathComponent("DroidLink Screenshots", isDirectory: true)
        try? FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)
        let destURL = destDir.appendingPathComponent(record.payload.fileName)
        do {
            if FileManager.default.fileExists(atPath: destURL.path) {
                try FileManager.default.removeItem(at: destURL)
            }
            try FileManager.default.copyItem(at: record.cachedFileURL, to: destURL)
            return destURL
        } catch {
            return nil
        }
    }

    public func dismissToast() {
        toastDismissTask?.cancel()
        toastDismissTask = nil
        toastPanel?.orderOut(nil)
        toastPanel?.close()
        toastPanel = nil
    }

    private func presentFloatingPreviewToast(_ record: ReceivedScreenshotRecord) {
        dismissToast()
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }

        let panelSize = NSSize(width: 340, height: 220)
        let visible = screen.visibleFrame
        let origin = NSPoint(
            x: visible.maxX - panelSize.width - 20,
            y: visible.maxY - panelSize.height - 20
        )

        let panel = NSPanel(
            contentRect: NSRect(origin: origin, size: panelSize),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.collectionBehavior = [.canJoinAllSpaces, .transient]
        panel.contentView = NSHostingView(
            rootView: ScreenshotPreviewToastView(
                record: record,
                onOpen: { [weak self] in
                    self?.openScreenshot(record)
                    self?.dismissToast()
                },
                onCopy: { [weak self] in
                    self?.copyScreenshotToClipboard(record)
                },
                onSave: { [weak self] in
                    if let saved = self?.saveScreenshot(record) {
                        NSWorkspace.shared.activateFileViewerSelecting([saved])
                    }
                    self?.dismissToast()
                },
                onExtractText: { [weak self] in
                    self?.onExtractText?(record)
                },
                onDismiss: { [weak self] in
                    self?.dismissToast()
                }
            )
        )
        panel.orderFrontRegardless()
        self.toastPanel = panel

        toastDismissTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            guard !Task.isCancelled else { return }
            self?.dismissToast()
        }
    }
}

private struct ScreenshotPreviewToastView: View {
    let record: ReceivedScreenshotRecord
    let onOpen: () -> Void
    let onCopy: () -> Void
    let onSave: () -> Void
    let onExtractText: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Android Screenshot", systemImage: "camera.viewfinder")
                    .font(.caption.bold())
                Spacer()
                Button(action: onDismiss) {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }

            if let nsImg = NSImage(contentsOf: record.cachedFileURL) {
                Image(nsImage: nsImg)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: 112)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            }

            HStack(spacing: 6) {
                Button("Open", action: onOpen)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                Button("Copy", action: onCopy)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                Button("Save", action: onSave)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                Button("Live Text", action: onExtractText)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                Spacer()
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(.ultraThinMaterial)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .stroke(Color.primary.opacity(0.14), lineWidth: 1)
        )
    }
}
