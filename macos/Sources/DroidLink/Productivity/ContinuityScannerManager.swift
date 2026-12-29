// Built with DroidLink by Vaibhav Tripathi.

#if canImport(AppKit)
import AppKit
#endif
import CryptoKit
import DroidLinkCore
import Foundation
#if canImport(PDFKit)
import PDFKit
#endif

public enum ScanDeliveryDestination: Equatable, Sendable {
    case targetFolder(URL)
    case clipboard
    case folderAndClipboard(URL)
}

public struct PendingDocumentScanSession: Equatable, Sendable {
    public let scanId: String
    public let targetDeviceId: String?
    public let outputFormat: String
    public let destination: ScanDeliveryDestination
    public let requestedAt: Date

    public init(
        scanId: String,
        targetDeviceId: String?,
        outputFormat: String,
        destination: ScanDeliveryDestination,
        requestedAt: Date = Date()
    ) {
        self.scanId = scanId
        self.targetDeviceId = targetDeviceId
        self.outputFormat = outputFormat
        self.destination = destination
        self.requestedAt = requestedAt
    }
}

public struct ScannedDocumentRecord: Identifiable, Equatable, Sendable {
    public var id: String { scanId }
    public let scanId: String
    public let fileName: String
    public let savedURL: URL?
    public let pageCount: Int
    public let mimeType: String
    public let sizeBytes: Int64
    public let sha256: String
    public let copiedToClipboard: Bool
    public let receivedAt: Date

    public init(
        scanId: String,
        fileName: String,
        savedURL: URL?,
        pageCount: Int,
        mimeType: String,
        sizeBytes: Int64,
        sha256: String,
        copiedToClipboard: Bool,
        receivedAt: Date = Date()
    ) {
        self.scanId = scanId
        self.fileName = fileName
        self.savedURL = savedURL
        self.pageCount = pageCount
        self.mimeType = mimeType
        self.sizeBytes = sizeBytes
        self.sha256 = sha256
        self.copiedToClipboard = copiedToClipboard
        self.receivedAt = receivedAt
    }
}

public struct LivePdfMarkupSession: Identifiable, Equatable, Sendable {
    public var id: String { documentId }
    public let documentId: String
    public let sourceURL: URL
    public let fileSha256: String
    public let targetDeviceId: String?
    public var annotationsByPage: [Int: [PdfMarkupAnnotationItem]]
    public var lastSyncedAt: Date

    public init(
        documentId: String,
        sourceURL: URL,
        fileSha256: String,
        targetDeviceId: String?,
        annotationsByPage: [Int: [PdfMarkupAnnotationItem]] = [:],
        lastSyncedAt: Date = Date()
    ) {
        self.documentId = documentId
        self.sourceURL = sourceURL
        self.fileSha256 = fileSha256
        self.targetDeviceId = targetDeviceId
        self.annotationsByPage = annotationsByPage
        self.lastSyncedAt = lastSyncedAt
    }
}

/// Pure annotation merge helper using LWW (`updatedAtMs`) per `annotationId`.
public enum PdfMarkupMergeEngine {
    public static func merge(
        existing: [PdfMarkupAnnotationItem],
        incoming: [PdfMarkupAnnotationItem]
    ) -> [PdfMarkupAnnotationItem] {
        var byId: [String: PdfMarkupAnnotationItem] = [:]
        for item in existing {
            byId[item.annotationId] = item
        }
        for item in incoming {
            if let prior = byId[item.annotationId] {
                if item.updatedAtMs >= prior.updatedAtMs {
                    byId[item.annotationId] = item
                }
            } else {
                byId[item.annotationId] = item
            }
        }
        return byId.values
            .filter { !$0.isDeleted }
            .sorted { $0.updatedAtMs < $1.updatedAtMs }
    }
}

/// `[FEAT-7]` macOS Continuity Document Scanner & Live PDF Markup / Signature Coordinator.
/// - Triggers `"Scan Document from Phone"` from Menu Bar, Dashboard, or Finder action.
/// - Routes received PDF/PNG scans into the user's chosen folder and/or Mac clipboard.
/// - Pushes local PDF/image files to Android for live stylus/finger signature & markup,
///   merging live annotations and syncing flattened results back in-place.
@MainActor
public final class ContinuityScannerManager: ObservableObject, DroidLinkFeatureModule {
    @Published public private(set) var activeScanSession: PendingDocumentScanSession?
    @Published public private(set) var recentScans: [ScannedDocumentRecord] = []
    @Published public private(set) var activeMarkupSessions: [String: LivePdfMarkupSession] = [:]
    @Published public var defaultDestinationFolder: URL
    @Published public private(set) var lastStatusMessage: String?

    public let handledTypes: Set<MessageType> = [
        .docScanResult,
        .pdfMarkupSync
    ]

    /// Hook provided by `AppState` / `DroidLinkAppState` to stream a local PDF/image to Android over mTLS.
    public var onSendFileForMarkup: ((_ fileURL: URL, _ targetDeviceId: String?) -> Void)?
    /// Hook to resolve an incoming transferred file URL by `transferId`.
    public var resolveIncomingTransferFile: ((_ transferId: String) -> URL?)?

    private weak var router: DroidLinkTransportRouter?
    private var pendingScanResultsByTransferId: [String: DocScanResultPayload] = [:]

    public init(
        router: DroidLinkTransportRouter? = nil,
        defaultDestinationFolder: URL? = nil
    ) {
        self.router = router
        let fallback = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Documents/DroidLink Scans", isDirectory: true)
        self.defaultDestinationFolder = defaultDestinationFolder ?? fallback
        try? FileManager.default.createDirectory(at: self.defaultDestinationFolder, withIntermediateDirectories: true)
    }

    public func attach(router: DroidLinkTransportRouter) {
        self.router = router
    }

    @discardableResult
    public func triggerDocumentScan(
        deviceId: String?,
        outputFormat: String = "pdf",
        destination: ScanDeliveryDestination? = nil,
        autoCrop: Bool = true,
        enhanceContrast: Bool = true,
        runOcr: Bool = true,
        maxPages: Int = 20
    ) -> PendingDocumentScanSession {
        let scanId = UUID().uuidString
        let effectiveDest = destination ?? .folderAndClipboard(defaultDestinationFolder)
        let session = PendingDocumentScanSession(
            scanId: scanId,
            targetDeviceId: deviceId,
            outputFormat: outputFormat,
            destination: effectiveDest
        )
        activeScanSession = session
        lastStatusMessage = "Requested document scan on Android…"

        let req = DocScanRequestPayload(
            scanId: scanId,
            outputFormat: outputFormat,
            autoCrop: autoCrop,
            enhanceContrast: enhanceContrast,
            runOcr: runOcr,
            maxPages: maxPages
        )
        Task {
            try? await router?.send(type: .docScanRequest, payload: req, toDeviceId: deviceId)
        }
        return session
    }

    /// Pushes a local PDF or image to the paired Android phone for live finger/stylus signature & markup.
    @discardableResult
    public func pushFileForLiveMarkup(
        fileURL: URL,
        toDeviceId deviceId: String?
    ) throws -> LivePdfMarkupSession {
        let data = try Data(contentsOf: fileURL)
        let sha = DroidLinkCrypto.sha256Hex(data)
        let documentId = UUID().uuidString

        let session = LivePdfMarkupSession(
            documentId: documentId,
            sourceURL: fileURL,
            fileSha256: sha,
            targetDeviceId: deviceId
        )
        activeMarkupSessions[documentId] = session
        lastStatusMessage = "Pushing \(fileURL.lastPathComponent) to phone for Live Markup…"

        onSendFileForMarkup?(fileURL, deviceId)

        let initPayload = PdfMarkupSyncPayload(
            documentId: documentId,
            fileSha256: sha,
            pageIndex: 0,
            annotations: []
        )
        Task {
            try? await router?.send(type: .pdfMarkupSync, payload: initPayload, toDeviceId: deviceId)
        }
        return session
    }

    /// Called when an mTLS file transfer completes; matches pending scan or markup return jobs.
    @discardableResult
    public func onTransferredFileArrived(transferId: String, localURL: URL) -> Bool {
        guard let result = pendingScanResultsByTransferId.removeValue(forKey: transferId) else {
            return false
        }
        _ = finalizeReceivedArtifact(result: result, transferredURL: localURL)
        return true
    }

    @discardableResult
    public func finalizeReceivedArtifact(
        result: DocScanResultPayload,
        transferredURL: URL?
    ) -> ScannedDocumentRecord {
        // Check if this is a flattened Live Markup return syncing back in-place!
        if var markupSession = activeMarkupSessions[result.scanId] {
            var finalURL: URL? = markupSession.sourceURL
            if let incoming = transferredURL, FileManager.default.fileExists(atPath: incoming.path) {
                do {
                    let updatedData = try Data(contentsOf: incoming)
                    try updatedData.write(to: markupSession.sourceURL, options: .atomic)
                    markupSession.lastSyncedAt = Date()
                    activeMarkupSessions[result.scanId] = markupSession
                    lastStatusMessage = "Synced signed markup back to \(markupSession.sourceURL.lastPathComponent)"
                } catch {
                    finalURL = incoming
                    lastStatusMessage = "Saved signed copy as \(incoming.lastPathComponent)"
                }
            }
            let record = ScannedDocumentRecord(
                scanId: result.scanId,
                fileName: result.fileName,
                savedURL: finalURL,
                pageCount: result.pageCount,
                mimeType: result.mimeType,
                sizeBytes: result.sizeBytes,
                sha256: result.sha256,
                copiedToClipboard: false
            )
            recentScans.insert(record, at: 0)
            return record
        }

        let destination = activeScanSession?.scanId == result.scanId
            ? activeScanSession!.destination
            : .folderAndClipboard(defaultDestinationFolder)

        var savedURL: URL?
        var copiedToClipboard = false

        if let incoming = transferredURL, FileManager.default.fileExists(atPath: incoming.path) {
            switch destination {
            case .targetFolder(let folder):
                savedURL = copyArtifact(incoming, toFolder: folder, preferredName: result.fileName)
            case .clipboard:
                copiedToClipboard = copyArtifactToMacClipboard(incoming, mimeType: result.mimeType)
                savedURL = incoming
            case .folderAndClipboard(let folder):
                let dest = copyArtifact(incoming, toFolder: folder, preferredName: result.fileName)
                savedURL = dest
                copiedToClipboard = copyArtifactToMacClipboard(dest ?? incoming, mimeType: result.mimeType)
            }
        }

        let record = ScannedDocumentRecord(
            scanId: result.scanId,
            fileName: result.fileName,
            savedURL: savedURL,
            pageCount: result.pageCount,
            mimeType: result.mimeType,
            sizeBytes: result.sizeBytes,
            sha256: result.sha256,
            copiedToClipboard: copiedToClipboard
        )
        recentScans.insert(record, at: 0)
        if activeScanSession?.scanId == result.scanId {
            activeScanSession = nil
        }
        lastStatusMessage = "Received \(result.pageCount)-page scan: \(result.fileName)"
        return record
    }

    /// Reads PDF page count using `PDFKit` (strictly `#if canImport(PDFKit)` guarded).
    public nonisolated static func pdfPageCount(at url: URL) -> Int? {
        #if canImport(PDFKit)
        return PDFDocument(url: url)?.pageCount
        #else
        return nil
        #endif
    }

    public func handle(envelope: RawWireEnvelope) async {
        switch envelope.type {
        case .docScanResult:
            guard let res = try? envelope.decodePayload(DocScanResultPayload.self) else { return }
            if !res.success {
                lastStatusMessage = res.errorMessage ?? "Document scan failed on phone"
                if activeScanSession?.scanId == res.scanId { activeScanSession = nil }
                return
            }
            if let tid = res.transferId, let resolved = resolveIncomingTransferFile?(tid) {
                _ = finalizeReceivedArtifact(result: res, transferredURL: resolved)
            } else if let tid = res.transferId {
                pendingScanResultsByTransferId[tid] = res
                lastStatusMessage = "Receiving \(res.fileName) (\(res.pageCount) page(s))…"
            } else {
                _ = finalizeReceivedArtifact(result: res, transferredURL: nil)
            }

        case .pdfMarkupSync:
            guard let sync = try? envelope.decodePayload(PdfMarkupSyncPayload.self) else { return }
            if var session = activeMarkupSessions[sync.documentId] {
                let merged = PdfMarkupMergeEngine.merge(
                    existing: session.annotationsByPage[sync.pageIndex] ?? [],
                    incoming: sync.annotations
                )
                session.annotationsByPage[sync.pageIndex] = merged
                session.lastSyncedAt = Date()
                activeMarkupSessions[sync.documentId] = session
                lastStatusMessage = "Updated page \(sync.pageIndex + 1) markup (\(merged.count) stroke(s))"
            }

        default:
            break
        }
    }

    private func copyArtifact(_ source: URL, toFolder folder: URL, preferredName: String) -> URL? {
        let safeName = DroidLinkValidation.sanitizeFileName(preferredName)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let dest = folder.appendingPathComponent(safeName)
            if FileManager.default.fileExists(atPath: dest.path) {
                try FileManager.default.removeItem(at: dest)
            }
            try FileManager.default.copyItem(at: source, to: dest)
            return dest
        } catch {
            return source
        }
    }

    private func copyArtifactToMacClipboard(_ fileURL: URL, mimeType: String) -> Bool {
        #if canImport(AppKit)
        let pb = NSPasteboard.general
        pb.clearContents()
        if mimeType.hasPrefix("image/"), let img = NSImage(contentsOf: fileURL) {
            pb.writeObjects([img, fileURL as NSURL])
            return true
        }
        return pb.writeObjects([fileURL as NSURL])
        #else
        return false
        #endif
    }
}
