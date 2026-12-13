import AppKit
import CryptoKit
import Foundation
import Network
import Security
import SwiftUI

public struct ChunkSpec: Equatable, Sendable {
    public let index: Int
    public let offsetBytes: Int64
    public let lengthBytes: Int
}

public struct ChunkTransferPlan: Equatable, Sendable {
    public let useParallelChunking: Bool
    public let chunkSizeBytes: Int
    public let parallelStreams: Int
    public let chunks: [ChunkSpec]
}

public enum ChunkTransferPlanner {
    public static let chunkedThresholdBytes: Int64 = 5 * 1024 * 1024 // > 5 MB
    public static let chunkSize2MB: Int = 2 * 1024 * 1024
    public static let chunkSize4MB: Int = 4 * 1024 * 1024
    public static let minParallelStreams: Int = 4
    public static let maxParallelStreams: Int = 6
    public static let defaultDataPort: UInt16 = 47926
    public static let frameMagic = Data("DLK2".utf8)
    public static let ackOk: UInt8 = 0x01
    public static let ackChecksumMismatch: UInt8 = 0x02

    public static func plan(forSize totalBytes: Int64, forcedChunkSize: Int? = nil, forcedStreams: Int? = nil) -> ChunkTransferPlan {
        guard totalBytes > 0 else {
            return ChunkTransferPlan(useParallelChunking: false, chunkSizeBytes: chunkSize2MB, parallelStreams: 1, chunks: [])
        }
        let useChunked = totalBytes > chunkedThresholdBytes || forcedChunkSize != nil
        let chunkSize = forcedChunkSize.map { max(256 * 1024, min($0, chunkSize4MB)) }
            ?? (totalBytes > 100 * 1024 * 1024 ? chunkSize4MB : chunkSize2MB)

        var chunks: [ChunkSpec] = []
        var offset: Int64 = 0
        var idx = 0
        while offset < totalBytes {
            let len = Int(min(Int64(chunkSize), totalBytes - offset))
            chunks.append(ChunkSpec(index: idx, offsetBytes: offset, lengthBytes: len))
            offset += Int64(len)
            idx += 1
        }

        let desiredStreams = forcedStreams ?? {
            if !useChunked { return 1 }
            if totalBytes > 250 * 1024 * 1024 { return 6 }
            if totalBytes > 50 * 1024 * 1024 { return 5 }
            return 4
        }()
        let streams = useChunked
            ? min(max(minParallelStreams, min(desiredStreams, maxParallelStreams)), max(1, chunks.count))
            : 1

        return ChunkTransferPlan(
            useParallelChunking: useChunked,
            chunkSizeBytes: chunkSize,
            parallelStreams: streams,
            chunks: chunks
        )
    }

    public static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    public static func sha256FileHex(url: URL) -> String {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return "" }
        defer { try? handle.close() }
        var hasher = SHA256()
        while autoreleasepool(invoking: {
            let chunk = handle.readData(ofLength: 128 * 1024)
            if chunk.isEmpty { return false }
            hasher.update(data: chunk)
            return true
        }) {}
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    public static func computeEtaSeconds(remainingBytes: Int64, speedBytesPerSec: Int64) -> Int64 {
        guard remainingBytes > 0, speedBytesPerSec > 0 else { return 0 }
        return (remainingBytes + speedBytesPerSec - 1) / speedBytesPerSec
    }

    public static func encodeChunkFrame(transferId: String, spec: ChunkSpec, sha256Hex: String, payload: Data) -> Data {
        let idData = Data(transferId.utf8)
        let shaData = Data(sha256Hex.utf8)
        var frame = Data(capacity: 24 + idData.count + shaData.count + payload.count)
        frame.append(frameMagic)
        var idLen = UInt16(idData.count).bigEndian
        withUnsafeBytes(of: &idLen) { frame.append(contentsOf: $0) }
        frame.append(idData)
        var idxBE = Int32(spec.index).bigEndian
        withUnsafeBytes(of: &idxBE) { frame.append(contentsOf: $0) }
        var offBE = spec.offsetBytes.bigEndian
        withUnsafeBytes(of: &offBE) { frame.append(contentsOf: $0) }
        var lenBE = Int32(spec.lengthBytes).bigEndian
        withUnsafeBytes(of: &lenBE) { frame.append(contentsOf: $0) }
        var shaLen = UInt16(shaData.count).bigEndian
        withUnsafeBytes(of: &shaLen) { frame.append(contentsOf: $0) }
        frame.append(shaData)
        frame.append(payload)
        return frame
    }
}

/// Parallel Multi-Stream Chunked File Transfer Engine for macOS (4–6 concurrent mTLS streams,
/// 2 MB–4 MB chunks, per-chunk SHA-256 verification, SQLite3 persistence & resume, live speed/ETA).
@MainActor
public final class ParallelChunkedTransferEngine: ObservableObject, DroidLinkFeatureModule {
    @Published public private(set) var history: [TransferHistoryRecord] = []
    @Published public var searchQuery: String = "" {
        didSet { reloadHistory() }
    }

    public let handledTypes: Set<MessageType> = [
        .chunkedTransferOffer,
        .chunkedTransferAccept,
        .chunkedTransferResumeQuery,
        .chunkedTransferResumeBitmap,
        .chunkedTransferChunkAck,
        .chunkedTransferPause,
        .chunkedTransferComplete
    ]

    public let store: TransferHistoryStore
    private weak var router: DroidLinkTransportRouter?
    private let keychain: DroidLinkKeychain
    private let dataQueue = DispatchQueue(label: "com.droidlink.macos.chunked", qos: .userInitiated, attributes: .concurrent)
    private var listener: NWListener?
    public private(set) var boundDataPort: UInt16 = ChunkTransferPlanner.defaultDataPort

    private var pendingAccepts: [String: CheckedContinuation<ChunkedTransferAcceptPayload?, Never>] = [:]
    private var pausedTransfers: Set<String> = []
    private var activeTasks: [String: Task<Void, Never>] = [:]
    private var inboundOffers: [String: ChunkedTransferOfferPayload] = [:]
    private var inboundPartURLs: [String: URL] = [:]
    private var inboundFinalURLs: [String: URL] = [:]
    private let fileWriteLock = NSLock()
    private let downloadsDirectory: URL

    public init(
        store: TransferHistoryStore = TransferHistoryStore(),
        keychain: DroidLinkKeychain = .shared,
        router: DroidLinkTransportRouter? = nil,
        downloadsDirectory: URL? = nil
    ) {
        self.store = store
        self.keychain = keychain
        self.router = router
        self.downloadsDirectory = downloadsDirectory ?? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first!
            .appendingPathComponent("DroidLink", isDirectory: true)
        reloadHistory()
    }

    public func attach(router: DroidLinkTransportRouter) {
        self.router = router
    }

    public func reloadHistory() {
        history = store.search(query: searchQuery)
    }

    public func startServer() {
        guard listener == nil else { return }
        guard let identityInfo = try? keychain.ensureIdentity(),
              let secIdentity = sec_identity_create(identityInfo.secIdentity) else { return }

        let tls = DroidLinkSessionManager.makeTLSParameters(secIdentity: secIdentity, peerCertBox: nil, isServer: true)
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let params = NWParameters(tls: tls, tcp: tcp)
        params.allowLocalEndpointReuse = true

        let port = NWEndpoint.Port(rawValue: ChunkTransferPlanner.defaultDataPort) ?? .any
        guard let created = (try? NWListener(using: params, on: port)) ?? (try? NWListener(using: params)) else { return }
        created.stateUpdateHandler = { [weak self] state in
            if case .ready = state, let actual = created.port?.rawValue {
                Task { @MainActor in self?.boundDataPort = actual }
            }
        }
        created.newConnectionHandler = { [weak self] conn in
            self?.handleInboundChunkConnection(conn)
        }
        created.start(queue: dataQueue)
        self.listener = created
    }

    public func stopServer() {
        listener?.cancel()
        listener = nil
        activeTasks.values.forEach { $0.cancel() }
        activeTasks.removeAll()
    }

    public func sendFile(
        url: URL,
        peerDeviceId: String,
        peerName: String,
        peerHost: String,
        existingTransferId: String? = nil
    ) -> String {
        let transferId = existingTransferId ?? UUID().uuidString
        pausedTransfers.remove(transferId)

        let task = Task {
            await runOutboundTransfer(
                transferId: transferId,
                fileURL: url,
                peerDeviceId: peerDeviceId,
                peerName: peerName,
                peerHost: peerHost
            )
        }
        activeTasks[transferId] = task
        return transferId
    }

    public func pauseTransfer(_ transferId: String, notifyPeer: Bool = true) {
        pausedTransfers.insert(transferId)
        activeTasks.removeValue(forKey: transferId)?.cancel()
        if var rec = store.record(byId: transferId) {
            rec.status = .paused
            rec.speedBytesPerSec = 0
            rec.etaSeconds = 0
            rec.errorMessage = "Paused"
            rec.updatedAtMs = Int64(Date().timeIntervalSince1970 * 1000)
            store.upsertRecord(rec)
            reloadHistory()
            if notifyPeer {
                Task {
                    try? await router?.send(
                        type: .chunkedTransferPause,
                        payload: ChunkedTransferPausePayload(transferId: transferId, paused: true, reason: "Paused on Mac"),
                        toDeviceId: rec.peerDeviceId
                    )
                }
            }
        }
    }

    public func resumeOrRetry(_ transferId: String, peerHost: String) {
        guard let rec = store.record(byId: transferId) else { return }
        if rec.direction == "OUTBOUND" {
            let url = URL(fileURLWithPath: rec.localPath)
            guard FileManager.default.fileExists(atPath: url.path) else { return }
            _ = sendFile(url: url, peerDeviceId: rec.peerDeviceId, peerName: rec.peerName, peerHost: peerHost, existingTransferId: rec.transferId)
        } else {
            let verified = Array(store.verifiedChunkIndices(for: transferId)).sorted()
            Task {
                try? await router?.send(
                    type: .chunkedTransferResumeBitmap,
                    payload: ChunkedTransferResumeBitmapPayload(
                        transferId: transferId,
                        verifiedChunkIndices: verified,
                        totalChunks: rec.totalChunks
                    ),
                    toDeviceId: rec.peerDeviceId
                )
            }
        }
    }

    public func onNetworkDropped() {
        for id in Array(activeTasks.keys) {
            pauseTransfer(id, notifyPeer: false)
            if var rec = store.record(byId: id) {
                rec.errorMessage = "Waiting for network to resume"
                store.upsertRecord(rec)
            }
        }
        reloadHistory()
    }

    public func deleteHistoryRecord(_ transferId: String) {
        store.deleteRecord(transferId: transferId)
        reloadHistory()
    }

    public func revealInFinder(_ localPath: String) {
        let url = URL(fileURLWithPath: localPath)
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            NSWorkspace.shared.open(url.deletingLastPathComponent())
        }
    }

    private func runOutboundTransfer(
        transferId: String,
        fileURL: URL,
        peerDeviceId: String,
        peerName: String,
        peerHost: String
    ) async {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
              let totalBytes = (attrs[.size] as? NSNumber)?.int64Value, totalBytes > 0 else { return }

        let plan = ChunkTransferPlanner.plan(forSize: totalBytes)
        let fileSha = ChunkTransferPlanner.sha256FileHex(url: fileURL)
        let localVerified = store.verifiedChunkIndices(for: transferId)
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)

        var record = TransferHistoryRecord(
            transferId: transferId,
            fileName: fileURL.lastPathComponent,
            mimeType: "application/octet-stream",
            direction: "OUTBOUND",
            peerDeviceId: peerDeviceId,
            peerName: peerName,
            localPath: fileURL.path,
            totalBytes: totalBytes,
            bytesTransferred: localVerified.reduce(0) { $0 + Int64(plan.chunks[$1].lengthBytes) },
            chunkSizeBytes: plan.chunkSizeBytes,
            totalChunks: plan.chunks.count,
            verifiedChunks: localVerified.count,
            parallelStreams: plan.parallelStreams,
            fileSha256: fileSha,
            status: .running,
            speedBytesPerSec: 0,
            etaSeconds: 0,
            errorMessage: nil,
            createdAtMs: nowMs,
            updatedAtMs: nowMs
        )
        store.upsertRecord(record)
        reloadHistory()

        try? await router?.send(
            type: .chunkedTransferOffer,
            payload: ChunkedTransferOfferPayload(
                transferId: transferId,
                fileName: fileURL.lastPathComponent,
                mimeType: "application/octet-stream",
                totalBytes: totalBytes,
                chunkSizeBytes: plan.chunkSizeBytes,
                totalChunks: plan.chunks.count,
                parallelStreams: plan.parallelStreams,
                fileSha256: fileSha,
                dataPort: Int(boundDataPort),
                senderName: QuickShareReceiver.macName()
            ),
            toDeviceId: peerDeviceId
        )

        let accept: ChunkedTransferAcceptPayload? = await withCheckedContinuation { cont in
            self.pendingAccepts[transferId] = cont
            Task {
                try? await Task.sleep(nanoseconds: 10_000_000_000)
                if let waiting = self.pendingAccepts.removeValue(forKey: transferId) {
                    waiting.resume(returning: nil)
                }
            }
        }

        guard let accept, accept.accepted else {
            record.status = accept == nil ? .paused : .cancelled
            record.errorMessage = accept?.reason ?? "Peer did not respond"
            store.upsertRecord(record)
            reloadHistory()
            return
        }

        let alreadyVerified = localVerified.union(Set(accept.verifiedChunkIndices))
        let pendingSpecs = plan.chunks.filter { !alreadyVerified.contains($0.index) }
        let streamCount = min(plan.parallelStreams, max(1, accept.maxParallelStreams))
        let workQueue = ChunkWorkQueue(specs: pendingSpecs)
        let startTime = Date()
        var bytesVerified = alreadyVerified.reduce(Int64(0)) { $0 + Int64(plan.chunks[$1].lengthBytes) }
        let initialBytes = bytesVerified
        var verifiedCount = alreadyVerified.count
        var networkFailed = false

        guard let identityInfo = try? keychain.ensureIdentity(),
              let secIdentity = sec_identity_create(identityInfo.secIdentity),
              let nwPort = NWEndpoint.Port(rawValue: UInt16(accept.dataPort)) else { return }

        await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<streamCount {
                group.addTask { [weak self] in
                    guard let self else { return false }
                    let tls = DroidLinkSessionManager.makeTLSParameters(secIdentity: secIdentity, peerCertBox: nil, isServer: false)
                    let tcp = NWProtocolTCP.Options()
                    tcp.noDelay = true
                    let conn = NWConnection(to: .hostPort(host: NWEndpoint.Host(peerHost), port: nwPort), using: NWParameters(tls: tls, tcp: tcp))
                    guard await Self.awaitConnectionReady(conn) else {
                        conn.cancel()
                        return false
                    }
                    defer { conn.cancel() }

                    guard let fh = try? FileHandle(forReadingFrom: fileURL) else { return false }
                    defer { try? fh.close() }

                    while let spec = await workQueue.next() {
                        if Task.isCancelled { return true }
                        let isPaused = await MainActor.run { self.pausedTransfers.contains(transferId) }
                        if isPaused { return true }

                        do {
                            try fh.seek(toOffset: UInt64(spec.offsetBytes))
                            let chunkData = fh.readData(ofLength: spec.lengthBytes)
                            let sha = ChunkTransferPlanner.sha256Hex(chunkData)
                            let frame = ChunkTransferPlanner.encodeChunkFrame(
                                transferId: transferId,
                                spec: spec,
                                sha256Hex: sha,
                                payload: chunkData
                            )
                            let ok = await Self.sendFrameAndReadAck(conn: conn, frame: frame, expectedIndex: spec.index)
                            guard ok else { return false }

                            _ = self.store.markChunkVerified(
                                transferId: transferId,
                                chunkIndex: spec.index,
                                offsetBytes: spec.offsetBytes,
                                lengthBytes: spec.lengthBytes,
                                sha256Hex: sha
                            )

                            await MainActor.run {
                                bytesVerified += Int64(spec.lengthBytes)
                                verifiedCount += 1
                                let elapsed = max(0.05, Date().timeIntervalSince(startTime))
                                let speed = Int64(Double(bytesVerified - initialBytes) / elapsed)
                                let eta = ChunkTransferPlanner.computeEtaSeconds(remainingBytes: totalBytes - bytesVerified, speedBytesPerSec: speed)
                                record.bytesTransferred = bytesVerified
                                record.verifiedChunks = verifiedCount
                                record.speedBytesPerSec = speed
                                record.etaSeconds = eta
                                record.updatedAtMs = Int64(Date().timeIntervalSince1970 * 1000)
                                self.store.upsertRecord(record)
                                self.reloadHistory()
                            }
                        } catch {
                            return false
                        }
                    }
                    return true
                }
            }
            for await workerOk in group {
                if !workerOk { networkFailed = true }
            }
        }

        if pausedTransfers.contains(transferId) || networkFailed {
            record.status = .paused
            record.speedBytesPerSec = 0
            record.etaSeconds = 0
            record.errorMessage = networkFailed ? "Waiting for network to resume" : "Paused"
            store.upsertRecord(record)
        } else if verifiedCount >= plan.chunks.count {
            record.status = .completed
            record.bytesTransferred = totalBytes
            record.verifiedChunks = plan.chunks.count
            record.speedBytesPerSec = 0
            record.etaSeconds = 0
            record.errorMessage = nil
            store.upsertRecord(record)
            try? await router?.send(
                type: .chunkedTransferComplete,
                payload: ChunkedTransferCompletePayload(
                    transferId: transferId,
                    success: true,
                    savedPath: fileURL.path,
                    fileSha256: fileSha
                ),
                toDeviceId: peerDeviceId
            )
        }
        reloadHistory()
        activeTasks.removeValue(forKey: transferId)
    }

    public func handle(envelope: RawWireEnvelope) async {
        switch envelope.type {
        case .chunkedTransferOffer:
            if let offer = try? ProtocolCodec.decodePayload(envelope, as: ChunkedTransferOfferPayload.self) {
                if listener == nil { startServer() }
                let finalURL = Self.resolveDestinationURL(
                    baseDirectory: downloadsDirectory,
                    fileName: offer.fileName,
                    relativePath: offer.relativePath
                )
                let parentDir = finalURL.deletingLastPathComponent()
                try? FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
                let safeName = finalURL.lastPathComponent
                let partURL = parentDir.appendingPathComponent(".\(offer.transferId).part")
                if !FileManager.default.fileExists(atPath: partURL.path) {
                    FileManager.default.createFile(atPath: partURL.path, contents: nil)
                    if let fh = try? FileHandle(forWritingTo: partURL) {
                        try? fh.truncate(atOffset: UInt64(offer.totalBytes))
                        try? fh.close()
                    }
                }
                inboundOffers[offer.transferId] = offer
                inboundPartURLs[offer.transferId] = partURL
                inboundFinalURLs[offer.transferId] = finalURL

                let verified = store.verifiedChunkIndices(for: offer.transferId)
                let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
                let rec = TransferHistoryRecord(
                    transferId: offer.transferId,
                    fileName: safeName,
                    mimeType: offer.mimeType,
                    direction: "INBOUND",
                    peerDeviceId: envelope.deviceId,
                    peerName: offer.senderName,
                    localPath: finalURL.path,
                    totalBytes: offer.totalBytes,
                    bytesTransferred: min(offer.totalBytes, Int64(verified.count * offer.chunkSizeBytes)),
                    chunkSizeBytes: offer.chunkSizeBytes,
                    totalChunks: offer.totalChunks,
                    verifiedChunks: verified.count,
                    parallelStreams: offer.parallelStreams,
                    fileSha256: offer.fileSha256,
                    status: .running,
                    speedBytesPerSec: 0,
                    etaSeconds: 0,
                    errorMessage: nil,
                    createdAtMs: nowMs,
                    updatedAtMs: nowMs
                )
                store.upsertRecord(rec)
                reloadHistory()

                try? await router?.send(
                    type: .chunkedTransferAccept,
                    payload: ChunkedTransferAcceptPayload(
                        transferId: offer.transferId,
                        accepted: true,
                        dataPort: Int(boundDataPort),
                        maxParallelStreams: ChunkTransferPlanner.maxParallelStreams,
                        verifiedChunkIndices: Array(verified).sorted()
                    ),
                    toDeviceId: envelope.deviceId
                )
            }
        case .chunkedTransferAccept:
            if let accept = try? ProtocolCodec.decodePayload(envelope, as: ChunkedTransferAcceptPayload.self),
               let cont = pendingAccepts.removeValue(forKey: accept.transferId) {
                cont.resume(returning: accept)
            }
        case .chunkedTransferResumeQuery:
            if let query = try? ProtocolCodec.decodePayload(envelope, as: ChunkedTransferResumeQueryPayload.self) {
                let verified = Array(store.verifiedChunkIndices(for: query.transferId)).sorted()
                let total = store.record(byId: query.transferId)?.totalChunks ?? 0
                try? await router?.send(
                    type: .chunkedTransferResumeBitmap,
                    payload: ChunkedTransferResumeBitmapPayload(
                        transferId: query.transferId,
                        verifiedChunkIndices: verified,
                        totalChunks: total
                    ),
                    toDeviceId: envelope.deviceId
                )
            }
        case .chunkedTransferPause:
            if let p = try? ProtocolCodec.decodePayload(envelope, as: ChunkedTransferPausePayload.self), p.paused {
                pauseTransfer(p.transferId, notifyPeer: false)
            }
        case .chunkedTransferComplete:
            if let done = try? ProtocolCodec.decodePayload(envelope, as: ChunkedTransferCompletePayload.self),
               done.success, var rec = store.record(byId: done.transferId) {
                rec.status = .completed
                rec.bytesTransferred = rec.totalBytes
                rec.verifiedChunks = rec.totalChunks
                store.upsertRecord(rec)
                reloadHistory()
            }
        default:
            break
        }
    }

    // MARK: - Inbound mTLS Chunk Stream Receiver

    private nonisolated func handleInboundChunkConnection(_ conn: NWConnection) {
        conn.start(queue: dataQueue)
        Task {
            guard await Self.awaitConnectionReady(conn) else {
                conn.cancel()
                return
            }
            defer { conn.cancel() }

            while true {
                guard let magic = await Self.receiveExact(conn: conn, length: 4),
                      magic == ChunkTransferPlanner.frameMagic,
                      let idLenData = await Self.receiveExact(conn: conn, length: 2) else { break }
                let idLen = Int(idLenData.withUnsafeBytes { $0.loadUnaligned(as: UInt16.self).bigEndian })
                guard let idData = await Self.receiveExact(conn: conn, length: idLen),
                      let transferId = String(data: idData, encoding: .utf8),
                      let metaData = await Self.receiveExact(conn: conn, length: 18) else { break }

                let chunkIndex = Int(metaData.subdata(in: 0..<4).withUnsafeBytes { $0.loadUnaligned(as: Int32.self).bigEndian })
                let offsetBytes = metaData.subdata(in: 4..<12).withUnsafeBytes { $0.loadUnaligned(as: Int64.self).bigEndian }
                let lengthBytes = Int(metaData.subdata(in: 12..<16).withUnsafeBytes { $0.loadUnaligned(as: Int32.self).bigEndian })
                let shaLen = Int(metaData.subdata(in: 16..<18).withUnsafeBytes { $0.loadUnaligned(as: UInt16.self).bigEndian })

                guard lengthBytes > 0, lengthBytes <= ChunkTransferPlanner.chunkSize4MB,
                      let shaData = await Self.receiveExact(conn: conn, length: shaLen),
                      let expectedSha = String(data: shaData, encoding: .utf8),
                      let payload = await Self.receiveExact(conn: conn, length: lengthBytes) else { break }

                let actualSha = ChunkTransferPlanner.sha256Hex(payload)
                let partURL = await MainActor.run { self.inboundPartURLs[transferId] }
                guard actualSha.lowercased() == expectedSha.lowercased(), let partURL else {
                    await Self.sendAck(conn: conn, status: ChunkTransferPlanner.ackChecksumMismatch, chunkIndex: chunkIndex)
                    continue
                }

                fileWriteLock.lock()
                if let fh = try? FileHandle(forWritingTo: partURL) {
                    try? fh.seek(toOffset: UInt64(offsetBytes))
                    fh.write(payload)
                    try? fh.close()
                }
                fileWriteLock.unlock()

                let totalVerified = store.markChunkVerified(
                    transferId: transferId,
                    chunkIndex: chunkIndex,
                    offsetBytes: offsetBytes,
                    lengthBytes: lengthBytes,
                    sha256Hex: actualSha
                )
                let verifiedCount = store.verifiedChunkIndices(for: transferId).count
                await Self.sendAck(conn: conn, status: ChunkTransferPlanner.ackOk, chunkIndex: chunkIndex)

                await MainActor.run {
                    guard var rec = self.store.record(byId: transferId) else { return }
                    rec.bytesTransferred = totalVerified
                    rec.verifiedChunks = verifiedCount
                    rec.updatedAtMs = Int64(Date().timeIntervalSince1970 * 1000)

                    if let offer = self.inboundOffers[transferId], verifiedCount >= offer.totalChunks,
                       let finalURL = self.inboundFinalURLs[transferId] {
                        let actualFileSha = ChunkTransferPlanner.sha256FileHex(url: partURL)
                        if offer.fileSha256.isEmpty || actualFileSha.lowercased() == offer.fileSha256.lowercased() {
                            try? FileManager.default.removeItem(at: finalURL)
                            try? FileManager.default.moveItem(at: partURL, to: finalURL)
                            rec.status = .completed
                            rec.localPath = finalURL.path
                            rec.bytesTransferred = rec.totalBytes
                            self.inboundOffers.removeValue(forKey: transferId)
                            self.inboundPartURLs.removeValue(forKey: transferId)
                        } else {
                            rec.status = .failed
                            rec.errorMessage = "Final file SHA-256 verification failed"
                        }
                    }
                    self.store.upsertRecord(rec)
                    self.reloadHistory()
                }
            }
        }
    }

    private nonisolated static func awaitConnectionReady(_ conn: NWConnection) async -> Bool {
        await withCheckedContinuation { cont in
            let resumed = NSLock()
            var done = false
            conn.stateUpdateHandler = { state in
                resumed.lock()
                defer { resumed.unlock() }
                guard !done else { return }
                switch state {
                case .ready:
                    done = true
                    cont.resume(returning: true)
                case .failed, .cancelled:
                    done = true
                    cont.resume(returning: false)
                default:
                    break
                }
            }
            conn.start(queue: DispatchQueue.global(qos: .userInitiated))
        }
    }

    private nonisolated static func sendFrameAndReadAck(conn: NWConnection, frame: Data, expectedIndex: Int) async -> Bool {
        let sent: Bool = await withCheckedContinuation { cont in
            conn.send(content: frame, completion: .contentProcessed { err in
                cont.resume(returning: err == nil)
            })
        }
        guard sent, let ack = await receiveExact(conn: conn, length: 5) else { return false }
        let status = ack[0]
        let idx = Int(ack.subdata(in: 1..<5).withUnsafeBytes { $0.loadUnaligned(as: Int32.self).bigEndian })
        return status == ChunkTransferPlanner.ackOk && idx == expectedIndex
    }

    private nonisolated static func sendAck(conn: NWConnection, status: UInt8, chunkIndex: Int) async {
        var data = Data(capacity: 5)
        data.append(status)
        var idxBE = Int32(chunkIndex).bigEndian
        withUnsafeBytes(of: &idxBE) { data.append(contentsOf: $0) }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            conn.send(content: data, completion: .contentProcessed { _ in cont.resume() })
        }
    }

    private nonisolated static func receiveExact(conn: NWConnection, length: Int) async -> Data? {
        var buffer = Data(capacity: length)
        while buffer.count < length {
            let needed = length - buffer.count
            let chunk: Data? = await withCheckedContinuation { cont in
                conn.receive(minimumIncompleteLength: 1, maximumLength: needed) { data, _, isComplete, err in
                    if err != nil { cont.resume(returning: nil); return }
                    if let data, !data.isEmpty { cont.resume(returning: data); return }
                    if isComplete { cont.resume(returning: nil); return }
                    cont.resume(returning: Data())
                }
            }
            guard let chunk, !chunk.isEmpty else { return nil }
            buffer.append(chunk)
        }
        return buffer
    }

    /// Resolves an inbound file path safely, honoring sanitized `YYYY/MM/...` relative paths
    /// (for Scheduled Auto-Backup) while preventing path traversal (`..` or leading `/`).
    public nonisolated static func resolveDestinationURL(
        baseDirectory: URL,
        fileName: String,
        relativePath: String?
    ) -> URL {
        let safeFileName = fileName
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "\\", with: "_")
            .replacingOccurrences(of: "..", with: "_")

        guard let rawRel = relativePath?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawRel.isEmpty else {
            return baseDirectory.appendingPathComponent(safeFileName)
        }

        let normalized = rawRel.replacingOccurrences(of: "\\", with: "/")
        let components = normalized
            .split(separator: "/")
            .map(String.init)
            .filter { !$0.isEmpty && $0 != "." && $0 != ".." }

        guard !components.isEmpty else {
            return baseDirectory.appendingPathComponent(safeFileName)
        }

        var targetDir = baseDirectory
        let hasFileSuffix = components.last == safeFileName || components.last?.contains(".") == true
        let folderSegments = hasFileSuffix ? Array(components.dropLast()) : components
        for seg in folderSegments {
            targetDir = targetDir.appendingPathComponent(seg, isDirectory: true)
        }
        let finalFileName = hasFileSuffix ? (components.last ?? safeFileName) : safeFileName
        return targetDir.appendingPathComponent(finalFileName)
    }
}

private actor ChunkWorkQueue {
    private var items: [ChunkSpec]
    private var cursor: Int = 0
    init(specs: [ChunkSpec]) { self.items = specs }
    func next() -> ChunkSpec? {
        guard cursor < items.count else { return nil }
        defer { cursor += 1 }
        return items[cursor]
    }
}

// MARK: - Searchable Transfer History View for macOS

public struct ParallelTransferHistoryView: View {
    @ObservedObject var engine: ParallelChunkedTransferEngine
    let peerHost: String

    public init(engine: ParallelChunkedTransferEngine, peerHost: String) {
        self.engine = engine
        self.peerHost = peerHost
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Parallel Chunked Transfer History", systemImage: "clock.arrow.circlepath")
                    .font(.headline)
                Spacer()
                TextField("Search files, peers, status…", text: $engine.searchQuery)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 240)
            }

            if engine.history.isEmpty {
                Text("No chunked transfers recorded yet. Files over 5 MB transfer across 4–6 parallel mTLS streams with per-chunk SHA-256 verification and automatic resume.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(engine.history) { rec in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Image(systemName: rec.direction == "OUTBOUND" ? "arrow.up.circle.fill" : "arrow.down.circle.fill")
                                .foregroundStyle(.blue)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(rec.fileName).font(.subheadline.weight(.semibold))
                                Text("\(rec.peerName) • \(ByteCountFormatter.string(fromByteCount: rec.totalBytes, countStyle: .file)) • \(rec.verifiedChunks)/\(rec.totalChunks) chunks SHA-256")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(rec.status.rawValue)
                                .font(.caption2.monospaced())
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Capsule().fill(Color.secondary.opacity(0.15)))
                        }

                        if rec.status == .running || rec.status == .paused {
                            ProgressView(value: rec.progressFraction)
                            HStack {
                                if rec.speedBytesPerSec > 0 {
                                    Text("\(ByteCountFormatter.string(fromByteCount: rec.speedBytesPerSec, countStyle: .file))/s • \(rec.parallelStreams) streams")
                                        .font(.caption.monospaced())
                                        .foregroundStyle(.blue)
                                } else if let err = rec.errorMessage {
                                    Text(err).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if rec.etaSeconds > 0 {
                                    Text("ETA \(rec.etaSeconds)s").font(.caption.monospaced()).foregroundStyle(.secondary)
                                }
                            }
                        }

                        HStack(spacing: 8) {
                            switch rec.status {
                            case .running:
                                Button("Pause") { engine.pauseTransfer(rec.transferId) }
                            case .paused, .failed, .cancelled:
                                Button(rec.status == .paused ? "Resume" : "Retry") {
                                    engine.resumeOrRetry(rec.transferId, peerHost: peerHost)
                                }
                                .buttonStyle(.borderedProminent)
                            case .completed:
                                Button("Reveal in Finder") { engine.revealInFinder(rec.localPath) }
                                    .buttonStyle(.bordered)
                            case .queued:
                                EmptyView()
                            }
                            Spacer()
                            Button(role: .destructive) {
                                engine.deleteHistoryRecord(rec.transferId)
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .windowBackgroundColor)))
                }
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color(nsColor: .controlBackgroundColor)))
    }
}
