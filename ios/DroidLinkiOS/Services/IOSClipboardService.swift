// Built with DroidLink by Vaibhav Tripathi.

import Combine
import DroidLinkCore
import Foundation
import UIKit

/// Pure deterministic clipboard loop guard & snippet merger (unit-testable without UIPasteboard).
public final class ClipboardSyncLogic: @unchecked Sendable {
    private let lock = NSLock()
    private var lastAppliedRemoteHash: String = ""
    private var lastPushedLocalHash: String = ""

    public init() {}

    public func shouldPushLocalText(_ text: String) -> Bool {
        let hash = DroidLinkCrypto.sha256Hex(Data(text.utf8))
        lock.lock()
        defer { lock.unlock() }
        if hash == lastAppliedRemoteHash || hash == lastPushedLocalHash {
            return false
        }
        lastPushedLocalHash = hash
        return true
    }

    public func recordRemoteTextApplied(_ text: String) {
        let hash = DroidLinkCrypto.sha256Hex(Data(text.utf8))
        lock.lock()
        lastAppliedRemoteHash = hash
        lastPushedLocalHash = hash
        lock.unlock()
    }

    public static func mergePinnedSnippets(
        local: [PinnedSnippetItem],
        incoming: [PinnedSnippetItem]
    ) -> [PinnedSnippetItem] {
        var byId: [String: PinnedSnippetItem] = [:]
        for item in local { byId[item.snippetId] = item }
        for item in incoming {
            if let existing = byId[item.snippetId] {
                if item.updatedAtMs > existing.updatedAtMs ||
                   (item.updatedAtMs == existing.updatedAtMs && item.isDeleted) {
                    byId[item.snippetId] = item
                }
            } else {
                byId[item.snippetId] = item
            }
        }
        return byId.values
            .filter { !$0.isDeleted }
            .sorted { $0.updatedAtMs > $1.updatedAtMs }
    }
}

/// Native iOS Universal Clipboard, Pinned Snippets, and Cross-Device File Copy-Paste service.
@MainActor
public final class IOSClipboardService: ObservableObject, DroidLinkFeatureModule {
    @Published public private(set) var history: [ClipboardPushPayload] = []
    @Published public private(set) var pinnedSnippets: [PinnedSnippetItem] = []
    @Published public private(set) var activeRemoteFileHandle: ClipboardFileHandlePayload?
    @Published public var searchQuery: String = ""

    public var filteredHistory: [ClipboardPushPayload] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return history }
        return history.filter { ($0.text ?? "").lowercased().contains(q) }
    }

    public let handledTypes: Set<MessageType> = [
        .clipboardPush,
        .clipboardHistoryResponse,
        .clipboardPinnedSync,
        .clipboardFileHandle,
        .clipboardFilePull
    ]

    private weak var router: DroidLinkTransportRouter?
    private let logic = ClipboardSyncLogic()
    private let snippetsURL: URL
    private var stagedLocalFilesByHandle: [String: URL] = [:]

    public init(storageDirectory: URL? = nil) {
        let base = storageDirectory ?? (FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory)
        let dir = base.appendingPathComponent("DroidLinkClipboard", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.snippetsURL = dir.appendingPathComponent("pinned-snippets-v2.json")
        loadSnippets()
    }

    public func attach(router: DroidLinkTransportRouter) {
        self.router = router
    }

    public func requestSync(deviceId: String? = nil) {
        Task {
            try? await router?.send(
                type: .clipboardSyncRequest,
                payload: ClipboardSyncRequestPayload(limit: 40),
                toDeviceId: deviceId
            )
            try? await router?.send(
                type: .clipboardPinnedSync,
                payload: ClipboardPinnedSyncPayload(snippets: pinnedSnippets, fullSync: true),
                toDeviceId: deviceId
            )
        }
    }

    public func pullLocalPasteboardIfChanged() {
        guard UIPasteboard.general.hasStrings,
              let text = UIPasteboard.general.string,
              !text.isEmpty,
              logic.shouldPushLocalText(text) else {
            return
        }
        pushTextToMac(text)
    }

    public func pushCurrentClipboard() {
        guard UIPasteboard.general.hasStrings,
              let text = UIPasteboard.general.string,
              !text.isEmpty else {
            return
        }
        pushTextToMac(text)
    }

    public func pushTextToMac(_ text: String) {
        guard !text.isEmpty else { return }
        let entry = ClipboardPushPayload(
            mimeType: "text/plain",
            text: text,
            sourceApp: "DroidLink iOS"
        )
        prependHistory(entry)
        Task {
            try? await router?.send(type: .clipboardPush, payload: entry, toDeviceId: nil)
        }
    }

    public func copyToLocalPasteboard(_ text: String) {
        logic.recordRemoteTextApplied(text)
        UIPasteboard.general.string = text
    }

    // MARK: - Pinned Snippets

    public func addOrUpdatePinnedSnippet(snippetId: String? = nil, title: String, text: String) {
        let item = PinnedSnippetItem(
            snippetId: snippetId ?? UUID().uuidString,
            title: title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Snippet" : title,
            text: text
        )
        pinnedSnippets = ClipboardSyncLogic.mergePinnedSnippets(local: pinnedSnippets, incoming: [item])
        saveSnippets()
        Task {
            try? await router?.send(
                type: .clipboardPinnedSync,
                payload: ClipboardPinnedSyncPayload(snippets: [item], fullSync: false),
                toDeviceId: nil
            )
        }
    }

    public func deletePinnedSnippet(_ snippet: PinnedSnippetItem) {
        let tombstone = PinnedSnippetItem(
            snippetId: snippet.snippetId,
            title: snippet.title,
            text: snippet.text,
            updatedAtMs: max(Int64(Date().timeIntervalSince1970 * 1000), snippet.updatedAtMs + 1),
            isDeleted: true
        )
        pinnedSnippets.removeAll { $0.snippetId == snippet.snippetId }
        saveSnippets()
        Task {
            try? await router?.send(
                type: .clipboardPinnedSync,
                payload: ClipboardPinnedSyncPayload(snippets: [tombstone], fullSync: false),
                toDeviceId: nil
            )
        }
    }

    // MARK: - Cross-Device File Copy-Paste

    public func stageFileForCopyPaste(fileURL: URL, mimeType: String = "application/octet-stream") {
        let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path)
        let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        let sha = ChunkTransferPlanner.sha256FileHex(url: fileURL)
        let handle = ClipboardFileHandlePayload(
            fileName: fileURL.lastPathComponent,
            mimeType: mimeType,
            sizeBytes: size,
            sha256: sha,
            sourcePlatform: DroidLinkPlatform.ios.rawValue
        )
        stagedLocalFilesByHandle[handle.handleId] = fileURL
        Task {
            try? await router?.send(type: .clipboardFileHandle, payload: handle, toDeviceId: nil)
        }
    }

    public func pullRemoteCopiedFile() {
        guard let handle = activeRemoteFileHandle else { return }
        Task {
            try? await router?.send(
                type: .clipboardFilePull,
                payload: ClipboardFilePullPayload(handleId: handle.handleId),
                toDeviceId: nil
            )
        }
    }

    // MARK: - DroidLinkFeatureModule

    public func handle(envelope: RawWireEnvelope) async {
        switch envelope.type {
        case .clipboardPush:
            guard let item = try? envelope.decodePayload(ClipboardPushPayload.self) else { return }
            prependHistory(item)
            if let text = item.text, !text.isEmpty {
                logic.recordRemoteTextApplied(text)
                UIPasteboard.general.string = text
            } else if let b64 = item.imageBase64,
                      let data = Data(base64Encoded: b64),
                      let image = UIImage(data: data) {
                UIPasteboard.general.image = image
            }

        case .clipboardHistoryResponse:
            guard let resp = try? envelope.decodePayload(ClipboardHistoryResponsePayload.self) else { return }
            for entry in resp.entries.reversed() {
                prependHistory(entry)
            }

        case .clipboardPinnedSync:
            guard let sync = try? envelope.decodePayload(ClipboardPinnedSyncPayload.self) else { return }
            pinnedSnippets = ClipboardSyncLogic.mergePinnedSnippets(local: pinnedSnippets, incoming: sync.snippets)
            saveSnippets()

        case .clipboardFileHandle:
            guard let handle = try? envelope.decodePayload(ClipboardFileHandlePayload.self) else { return }
            activeRemoteFileHandle = handle

        default:
            break
        }
    }

    private func prependHistory(_ item: ClipboardPushPayload) {
        history.removeAll { $0.entryId == item.entryId || ($0.text != nil && $0.text == item.text) }
        history.insert(item, at: 0)
        if history.count > 60 {
            history = Array(history.prefix(60))
        }
    }

    private func loadSnippets() {
        guard let data = try? Data(contentsOf: snippetsURL),
              let decoded = try? JSONDecoder().decode([PinnedSnippetItem].self, from: data) else {
            return
        }
        pinnedSnippets = decoded.filter { !$0.isDeleted }
    }

    private func saveSnippets() {
        guard let data = try? JSONEncoder().encode(pinnedSnippets) else { return }
        try? data.write(to: snippetsURL, options: .atomic)
    }
}
