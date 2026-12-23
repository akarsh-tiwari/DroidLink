// Built with DroidLink by Vaibhav Tripathi.

import CryptoKit
import Foundation
import Network
import Security
#if canImport(Combine)
import Combine
#endif

/// Cross-platform parallel multi-stream mTLS chunked file transfer engine (4–6 concurrent TCP streams,
/// 2–4 MB chunks, per-chunk SHA-256 verification, SQLite3 resume bitmap, live speed & ETA).
/// Used directly by `DroidLinkiOS` and reusable on macOS.
@MainActor
public final class ParallelChunkedTransferClient: ObservableObject, DroidLinkFeatureModule {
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
    public let downloadsDirectory: URL
    private weak var router: DroidLinkTransportRouter?
    private let localDeviceNameProvider: @Sendable () -> String
    private let identityProvider: @Sendable () -> DroidLinkIdentityMaterial?
    private let dataQueue = DispatchQueue(label: "com.droidlink.core.chunked.io", qos: .userInitiated, attributes: .concurrent)

    private var pendingAccepts: [String: CheckedContinuation<ChunkedTransferAcceptPayload?, Never>] = [:]
    private var pausedTransfers: Set<String> = []
    private var cancelledTransfers: Set<String> = []
    private var activeTasks: [String: Task<Void, Never>] = [:]
    private var inboundOffers: [String: ChunkedTransferOfferPayload] = [:]
    private var inboundPartURLs: [String: URL] = [:]
    private var inboundFinalURLs: [String: URL] = [:]
    private let fileWriteLock = NSLock()
    private var listener: NWListener?
    public private(set) var boundDataPort: UInt16 = ChunkTransferPlanner.defaultDataPort

    public init(
        store: TransferHistoryStore = TransferHistoryStore(),
        downloadsDirectory: URL? = nil,
        router: DroidLinkTransportRouter? = nil,
        localDeviceNameProvider: @escaping @Sendable () -> String = { "DroidLink" },
        identityProvider: @escaping @Sendable () -> DroidLinkIdentityMaterial? = { nil }
    ) {
        self.store = store
        self.router = router
        self.localDeviceNameProvider = localDeviceNameProvider
        self.identityProvider = identityProvider
        if let downloadsDirectory {
            self.downloadsDirectory = downloadsDirectory
        } else {
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.downloadsDirectory = docs.appendingPathComponent("DroidLinkReceived", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: self.downloadsDirectory, withIntermediateDirectories: true)
        reloadHistory()
    }

    public func attach(router: DroidLinkTransportRouter) {
        self.router = router
    }

    public func reloadHistory() {
        history = store.search(query: searchQuery)
    }

    public func startInboundDataListener(expectedPeerFingerprint: String?) {
        stopInboundDataListener()
        guard let identity = identityProvider()?.secIdentity else { return }
        let tls = DroidLinkTLSParameters.makeTLSOptions(
            localIdentity: identity,
            expectedPeerFingerprint: expectedPeerFingerprint,
            allowUnpinnedForPairing: false,
            verifyQueue: dataQueue
        )
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let params = NWParameters(tls: tls, tcp: tcp)
        let preferredPort = NWEndpoint.Port(rawValue: ChunkTransferPlanner.defaultDataPort)
        guard let nwListener = try? NWListener(using: params, on: preferredPort ?? .any) else { return }

        nwListener.stateUpdateHandler = { [weak self] state in
            if case .ready = state, let port = nwListener.port?.rawValue {
                Task { @MainActor [weak self] in
                    self?.boundDataPort = port
                }
            }
        }
        nwListener.newConnectionHandler = { [weak self] connection in
            self?.acceptInboundStream(connection)
        }
        nwListener.start(queue: dataQueue)
        self.listener = nwListener
    }

    public func stopInboundDataListener() {
        listener?.cancel()
        listener = nil
    }

    /// Sends a local file to a connected Mac using 4–6 parallel mTLS chunk streams with resume support.
    @discardableResult
    public func sendFile(
        fileURL: URL,
        mimeType: String,
        peerDeviceId: String,
        peerName: String,
        peerHost: String,
        peerFingerprint: String,
        dataPort: UInt16 = ChunkTransferPlanner.defaultDataPort,
        relativePath: String? = nil,
        existingTransferId: String? = nil
    ) -> String {
        let transferId = existingTransferId ?? UUID().uuidString
        let fileName = fileURL.lastPathComponent
        let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path)
        let totalBytes = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        let plan = ChunkTransferPlanner.plan(forSize: totalBytes)
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)

        let existing = store.record(byId: transferId)
        let sha = existing?.fileSha256.isEmpty == false ? existing!.fileSha256 : ChunkTransferPlanner.sha256FileHex(url: fileURL)

        let initialRecord = TransferHistoryRecord(
            transferId: transferId,
            fileName: fileName,
            mimeType: mimeType,
            direction: .outbound,
            peerDeviceId: peerDeviceId,
            peerName: peerName,
            localPath: fileURL.path,
            totalBytes: totalBytes,
            bytesTransferred: store.verifiedBytesTotal(for: transferId),
            chunkSizeBytes: plan.chunkSizeBytes,
            totalChunks: max(1, plan.chunks.count),
            verifiedChunks: store.verifiedChunkIndices(for: transferId).count,
            parallelStreams: plan.parallelStreams,
            fileSha256: sha,
            status: .queued,
            createdAtMs: existing?.createdAtMs ?? nowMs,
            updatedAtMs: nowMs
        )
        store.upsertRecord(initialRecord)
        reloadHistory()

        pausedTransfers.remove(transferId)
        cancelledTransfers.remove(transferId)

        let task = Task<Void, Never> { [weak self] in
            guard let self else { return }
            await self.runOutboundTransfer(
                transferId: transferId,
                fileURL: fileURL,
                mimeType: mimeType,
                peerDeviceId: peerDeviceId,
                peerHost: peerHost,
                peerFingerprint: peerFingerprint,
                defaultDataPort: dataPort,
                relativePath: relativePath,
                plan: plan,
                fileSha256: sha
            )
        }
        activeTasks[transferId] = task
        return transferId
    }

    public func pauseTransfer(transferId: String) {
        pausedTransfers.insert(transferId)
        activeTasks[transferId]?.cancel()
        activeTasks.removeValue(forKey: transferId)
        if var rec = store.record(byId: transferId) {
            rec.status = .paused
            rec.speedBytesPerSec = 0
            rec.updatedAtMs = Int64(Date().timeIntervalSince1970 * 1000)
            store.upsertRecord(rec)
            reloadHistory()
        }
        Task {
            try? await router?.send(
                type: .chunkedTransferPause,
                payload: ChunkedTransferPausePayload(transferId: transferId, paused: true, reason: "user_paused"),
                toDeviceId: nil
            )
        }
    }

    public func cancelTransfer(transferId: String) {
        cancelledTransfers.insert(transferId)
        activeTasks[transferId]?.cancel()
        activeTasks.removeValue(forKey: transferId)
        if var rec = store.record(byId: transferId) {
            rec.status = .cancelled
            rec.speedBytesPerSec = 0
            rec.updatedAtMs = Int64(Date().timeIntervalSince1970 * 1000)
            store.upsertRecord(rec)
            reloadHistory()
        }
    }

    public func deleteHistoryRecord(transferId: String) {
        cancelTransfer(transferId: transferId)
        store.deleteRecord(transferId: transferId)
        reloadHistory()
    }

    // MARK: - DroidLinkFeatureModule

    public func handle(envelope: RawWireEnvelope) async {
        switch envelope.type {
        case .chunkedTransferOffer:
            guard let offer = try? envelope.decodePayload(ChunkedTransferOfferPayload.self) else { return }
            await handleInboundOffer(offer, fromDeviceId: envelope.deviceId)

        case .chunkedTransferAccept:
            guard let accept = try? envelope.decodePayload(ChunkedTransferAcceptPayload.self) else { return }
            if let cont = pendingAccepts.removeValue(forKey: accept.transferId) {
                cont.resume(returning: accept)
            }

        case .chunkedTransferResumeQuery:
            guard let query = try? envelope.decodePayload(ChunkedTransferResumeQueryPayload.self) else { return }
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

        case .chunkedTransferChunkAck:
            guard let ack = try? envelope.decodePayload(ChunkedTransferChunkAckPayload.self) else { return }
            if ack.verified, var rec = store.record(byId: ack.transferId) {
                rec.bytesTransferred = max(rec.bytesTransferred, ack.bytesVerifiedTotal)
                rec.verifiedChunks = max(rec.verifiedChunks, store.verifiedChunkIndices(for: ack.transferId).count)
                rec.updatedAtMs = Int64(Date().timeIntervalSince1970 * 1000)
                store.upsertRecord(rec)
                reloadHistory()
            }

        case .chunkedTransferPause:
            guard let pause = try? envelope.decodePayload(ChunkedTransferPausePayload.self) else { return }
            if pause.paused {
                pausedTransfers.insert(pause.transferId)
                if var rec = store.record(byId: pause.transferId) {
                    rec.status = .paused
                    store.upsertRecord(rec)
                    reloadHistory()
                }
            }

        case .chunkedTransferComplete:
            guard let complete = try? envelope.decodePayload(ChunkedTransferCompletePayload.self) else { return }
            if var rec = store.record(byId: complete.transferId) {
                rec.status = complete.success ? .completed : .failed
                if complete.success {
                    rec.bytesTransferred = rec.totalBytes
                    rec.verifiedChunks = rec.totalChunks
                    rec.etaSeconds = 0
                }
                rec.errorMessage = complete.errorMessage
                rec.updatedAtMs = Int64(Date().timeIntervalSince1970 * 1000)
                store.upsertRecord(rec)
                reloadHistory()
            }

        default:
            break
        }
    }

    // MARK: - Outbound Parallel Pipeline

    private func runOutboundTransfer(
        transferId: String,
        fileURL: URL,
        mimeType: String,
        peerDeviceId: String,
        peerHost: String,
        peerFingerprint: String,
        defaultDataPort: UInt16,
        relativePath: String?,
        plan: ChunkTransferPlan,
        fileSha256: String
    ) async {
        defer { activeTasks.removeValue(forKey: transferId) }
        guard let router else {
            markFailure(transferId: transferId, reason: "Not connected to Mac")
            return
        }

        let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path)
        let totalBytes = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        guard totalBytes > 0 else {
            markFailure(transferId: transferId, reason: "Empty or unreadable file")
            return
        }

        let offer = ChunkedTransferOfferPayload(
            transferId: transferId,
            fileName: fileURL.lastPathComponent,
            mimeType: mimeType,
            totalBytes: totalBytes,
            chunkSizeBytes: plan.chunkSizeBytes,
            totalChunks: plan.chunks.count,
            parallelStreams: plan.parallelStreams,
            fileSha256: fileSha256,
            dataPort: Int(defaultDataPort),
            senderName: localDeviceNameProvider(),
            relativePath: relativePath
        )

        do {
            try await router.send(type: .chunkedTransferOffer, payload: offer, toDeviceId: peerDeviceId)
        } catch {
            markFailure(transferId: transferId, reason: "Offer failed: \(error.localizedDescription)")
            return
        }

        let accept = await waitForAccept(transferId: transferId, timeoutSeconds: 15)
        guard let accept, accept.accepted else {
            markFailure(transferId: transferId, reason: accept?.reason ?? "Transfer rejected or timed out")
            return
        }

        let remotePort = UInt16(clamping: accept.dataPort > 0 ? accept.dataPort : Int(defaultDataPort))
        let remoteVerified = Set(accept.verifiedChunkIndices)
        let localVerified = store.verifiedChunkIndices(for: transferId)
        let alreadyDone = remoteVerified.union(localVerified)
        let remainingChunks = plan.chunks.filter { !alreadyDone.contains($0.index) }

        if var rec = store.record(byId: transferId) {
            rec.status = .running
            rec.verifiedChunks = alreadyDone.count
            rec.bytesTransferred = store.verifiedBytesTotal(for: transferId)
            rec.updatedAtMs = Int64(Date().timeIntervalSince1970 * 1000)
            store.upsertRecord(rec)
            reloadHistory()
        }

        if remainingChunks.isEmpty {
            markCompleted(transferId: transferId, totalBytes: totalBytes, totalChunks: plan.chunks.count)
            return
        }

        let streamCount = max(1, min(min(plan.parallelStreams, accept.maxParallelStreams), remainingChunks.count))
        let workQueue = ChunkWorkQueue(chunks: remainingChunks)
        let startTime = Date()
        let startingBytes = store.verifiedBytesTotal(for: transferId)
        let clientIdentity = identityProvider()?.secIdentity

        var streamFailedError: String?
        await withTaskGroup(of: String?.self) { group in
            for _ in 0..<streamCount {
                group.addTask { [weak self] in
                    guard let self else { return "Cancelled" }
                    return await self.runWorkerStream(
                        transferId: transferId,
                        fileURL: fileURL,
                        totalBytes: totalBytes,
                        totalChunks: plan.chunks.count,
                        peerHost: peerHost,
                        peerPort: remotePort,
                        peerFingerprint: peerFingerprint,
                        clientIdentity: clientIdentity,
                        workQueue: workQueue,
                        startTime: startTime,
                        startingBytes: startingBytes
                    )
                }
            }
            for await err in group {
                if let err, streamFailedError == nil {
                    streamFailedError = err
                }
            }
        }

        if pausedTransfers.contains(transferId) || cancelledTransfers.contains(transferId) {
            return
        }

        if let err = streamFailedError {
            markFailure(transferId: transferId, reason: err)
            return
        }

        let verifiedNow = store.verifiedChunkIndices(for: transferId)
        if verifiedNow.count >= plan.chunks.count {
            try? await router.send(
                type: .chunkedTransferComplete,
                payload: ChunkedTransferCompletePayload(
                    transferId: transferId,
                    success: true,
                    savedPath: nil,
                    fileSha256: fileSha256,
                    errorMessage: nil
                ),
                toDeviceId: peerDeviceId
            )
            markCompleted(transferId: transferId, totalBytes: totalBytes, totalChunks: plan.chunks.count)
        } else {
            markFailure(transferId: transferId, reason: "Incomplete chunk verification (\(verifiedNow.count)/\(plan.chunks.count))")
        }
    }

    private func waitForAccept(transferId: String, timeoutSeconds: TimeInterval) async -> ChunkedTransferAcceptPayload? {
        await withCheckedContinuation { continuation in
            pendingAccepts[transferId] = continuation
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
                if let pending = self?.pendingAccepts.removeValue(forKey: transferId) {
                    pending.resume(returning: nil)
                }
            }
        }
    }

    private nonisolated func runWorkerStream(
        transferId: String,
        fileURL: URL,
        totalBytes: Int64,
        totalChunks: Int,
        peerHost: String,
        peerPort: UInt16,
        peerFingerprint: String,
        clientIdentity: SecIdentity?,
        workQueue: ChunkWorkQueue,
        startTime: Date,
        startingBytes: Int64
    ) async -> String? {
        guard let nwPort = NWEndpoint.Port(rawValue: peerPort) else { return "Invalid data port" }
        let tls = DroidLinkTLSParameters.makeTLSOptions(
            localIdentity: clientIdentity,
            expectedPeerFingerprint: peerFingerprint,
            allowUnpinnedForPairing: false,
            verifyQueue: dataQueue
        )
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = 12
        let conn = NWConnection(to: .hostPort(host: .init(peerHost), port: nwPort), using: NWParameters(tls: tls, tcp: tcp))
        defer { conn.cancel() }

        do {
            try await connectConnection(conn, on: dataQueue)
        } catch {
            return "Stream connect failed: \(error.localizedDescription)"
        }

        guard let handle = try? FileHandle(forReadingFrom: fileURL) else {
            return "Unable to open source file"
        }
        defer { try? handle.close() }

        while let spec = workQueue.next() {
            let shouldStop = await MainActor.run {
                self.pausedTransfers.contains(transferId) || self.cancelledTransfers.contains(transferId)
            }
            if shouldStop || Task.isCancelled { return nil }

            do {
                try handle.seek(toOffset: UInt64(spec.offsetBytes))
                let payload = handle.readData(ofLength: spec.lengthBytes)
                guard payload.count == spec.lengthBytes else {
                    return "Short file read at chunk \(spec.index)"
                }
                let sha = ChunkTransferPlanner.sha256Hex(payload)
                let frame = ChunkTransferPlanner.encodeChunkFrame(
                    transferId: transferId,
                    spec: spec,
                    sha256Hex: sha,
                    payload: payload
                )

                var attempts = 0
                var acked = false
                while attempts < 3 && !acked {
                    attempts += 1
                    try await sendAll(frame, on: conn)
                    let ackBytes = try await readExact(5, from: conn)
                    let status = ackBytes[ackBytes.startIndex]
                    if status == ChunkTransferPlanner.ackOk {
                        acked = true
                    } else if attempts >= 3 {
                        return "Chunk \(spec.index) checksum rejected"
                    }
                }

                let verifiedBytes = store.markChunkVerified(
                    transferId: transferId,
                    chunkIndex: spec.index,
                    offsetBytes: spec.offsetBytes,
                    lengthBytes: spec.lengthBytes,
                    sha256Hex: sha
                )
                let verifiedCount = store.verifiedChunkIndices(for: transferId).count
                let elapsed = max(0.05, Date().timeIntervalSince(startTime))
                let deltaBytes = max(0, verifiedBytes - startingBytes)
                let speedBps = Int64(Double(deltaBytes) / elapsed)
                let eta = ChunkTransferPlanner.computeEtaSeconds(
                    remainingBytes: max(0, totalBytes - verifiedBytes),
                    speedBytesPerSec: speedBps
                )

                await MainActor.run {
                    if var rec = self.store.record(byId: transferId) {
                        rec.bytesTransferred = verifiedBytes
                        rec.verifiedChunks = verifiedCount
                        rec.speedBytesPerSec = speedBps
                        rec.etaSeconds = eta
                        rec.updatedAtMs = Int64(Date().timeIntervalSince1970 * 1000)
                        self.store.upsertRecord(rec)
                        self.reloadHistory()
                    }
                }
            } catch {
                return "Chunk \(spec.index) I/O error: \(error.localizedDescription)"
            }
        }
        return nil
    }

    // MARK: - Inbound Offer & Receiver

    private func handleInboundOffer(_ offer: ChunkedTransferOfferPayload, fromDeviceId: String) async {
        inboundOffers[offer.transferId] = offer
        let finalURL = ChunkTransferPlanner.resolveDestinationURL(
            baseDirectory: downloadsDirectory,
            fileName: offer.fileName,
            relativePath: offer.relativePath
        )
        let partURL = finalURL.appendingPathExtension("dlpart")
        try? FileManager.default.createDirectory(at: finalURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: partURL.path) {
            FileManager.default.createFile(atPath: partURL.path, contents: nil)
        }
        inboundFinalURLs[offer.transferId] = finalURL
        inboundPartURLs[offer.transferId] = partURL

        let verified = Array(store.verifiedChunkIndices(for: offer.transferId)).sorted()
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let record = TransferHistoryRecord(
            transferId: offer.transferId,
            fileName: offer.fileName,
            mimeType: offer.mimeType,
            direction: .inbound,
            peerDeviceId: fromDeviceId,
            peerName: offer.senderName,
            localPath: finalURL.path,
            totalBytes: offer.totalBytes,
            bytesTransferred: store.verifiedBytesTotal(for: offer.transferId),
            chunkSizeBytes: offer.chunkSizeBytes,
            totalChunks: offer.totalChunks,
            verifiedChunks: verified.count,
            parallelStreams: offer.parallelStreams,
            fileSha256: offer.fileSha256,
            status: .running,
            createdAtMs: nowMs,
            updatedAtMs: nowMs
        )
        store.upsertRecord(record)
        reloadHistory()

        try? await router?.send(
            type: .chunkedTransferAccept,
            payload: ChunkedTransferAcceptPayload(
                transferId: offer.transferId,
                accepted: true,
                dataPort: Int(boundDataPort),
                maxParallelStreams: ChunkTransferPlanner.maxParallelStreams,
                verifiedChunkIndices: verified
            ),
            toDeviceId: fromDeviceId
        )
    }

    private nonisolated func acceptInboundStream(_ conn: NWConnection) {
        conn.start(queue: dataQueue)
        Task { [weak self] in
            guard let self else { return }
            defer { conn.cancel() }
            while !Task.isCancelled {
                do {
                    let magic = try await self.readExact(4, from: conn)
                    guard magic == ChunkTransferPlanner.frameMagic else { break }
                    let idLen = Int(try await self.readUInt16BE(from: conn))
                    let idData = try await self.readExact(idLen, from: conn)
                    guard let transferId = String(data: idData, encoding: .utf8) else { break }
                    let chunkIndex = Int(try await self.readInt32BE(from: conn))
                    let offsetBytes = try await self.readInt64BE(from: conn)
                    let lengthBytes = Int(try await self.readInt32BE(from: conn))
                    let shaLen = Int(try await self.readUInt16BE(from: conn))
                    let shaData = try await self.readExact(shaLen, from: conn)
                    let expectedSha = String(data: shaData, encoding: .utf8) ?? ""
                    guard lengthBytes > 0, lengthBytes <= ChunkTransferPlanner.chunkSize4MB else { break }
                    let payload = try await self.readExact(lengthBytes, from: conn)
                    let actualSha = ChunkTransferPlanner.sha256Hex(payload)
                    let matches = actualSha.caseInsensitiveCompare(expectedSha) == .orderedSame

                    var ack = Data(capacity: 5)
                    ack.append(matches ? ChunkTransferPlanner.ackOk : ChunkTransferPlanner.ackChecksumMismatch)
                    var idxBE = Int32(chunkIndex).bigEndian
                    withUnsafeBytes(of: &idxBE) { ack.append(contentsOf: $0) }

                    if matches {
                        let urls = await MainActor.run {
                            (self.inboundPartURLs[transferId], self.inboundFinalURLs[transferId], self.inboundOffers[transferId])
                        }
                        if let partURL = urls.0 {
                            self.fileWriteLock.withLock {
                                if let handle = try? FileHandle(forWritingTo: partURL) {
                                    try? handle.seek(toOffset: UInt64(offsetBytes))
                                    handle.write(payload)
                                    try? handle.close()
                                }
                            }

                            let verifiedTotal = self.store.markChunkVerified(
                                transferId: transferId,
                                chunkIndex: chunkIndex,
                                offsetBytes: offsetBytes,
                                lengthBytes: lengthBytes,
                                sha256Hex: actualSha
                            )
                            let verifiedCount = self.store.verifiedChunkIndices(for: transferId).count
                            await MainActor.run {
                                if var rec = self.store.record(byId: transferId) {
                                    rec.bytesTransferred = verifiedTotal
                                    rec.verifiedChunks = verifiedCount
                                    if let offer = urls.2, verifiedCount >= offer.totalChunks, let finalURL = urls.1 {
                                        try? FileManager.default.removeItem(at: finalURL)
                                        try? FileManager.default.moveItem(at: partURL, to: finalURL)
                                        rec.status = .completed
                                        rec.etaSeconds = 0
                                    }
                                    rec.updatedAtMs = Int64(Date().timeIntervalSince1970 * 1000)
                                    self.store.upsertRecord(rec)
                                    self.reloadHistory()
                                }
                            }
                        }
                    }
                    try await self.sendAll(ack, on: conn)
                } catch {
                    break
                }
            }
        }
    }

    private func markCompleted(transferId: String, totalBytes: Int64, totalChunks: Int) {
        if var rec = store.record(byId: transferId) {
            rec.status = .completed
            rec.bytesTransferred = totalBytes
            rec.verifiedChunks = totalChunks
            rec.speedBytesPerSec = 0
            rec.etaSeconds = 0
            rec.errorMessage = nil
            rec.updatedAtMs = Int64(Date().timeIntervalSince1970 * 1000)
            store.upsertRecord(rec)
            reloadHistory()
        }
    }

    private func markFailure(transferId: String, reason: String) {
        if var rec = store.record(byId: transferId) {
            rec.status = .failed
            rec.speedBytesPerSec = 0
            rec.errorMessage = reason
            rec.updatedAtMs = Int64(Date().timeIntervalSince1970 * 1000)
            store.upsertRecord(rec)
            reloadHistory()
        }
    }

    // MARK: - Low-Level Network Async Helpers

    private nonisolated func connectConnection(_ conn: NWConnection, on queue: DispatchQueue) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let resumed = LockedBool()
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if resumed.setIfFalse() { cont.resume() }
                case .failed(let err):
                    if resumed.setIfFalse() { cont.resume(throwing: err) }
                case .cancelled:
                    if resumed.setIfFalse() {
                        cont.resume(throwing: NSError(domain: "DroidLink.Chunked", code: 2, userInfo: [NSLocalizedDescriptionKey: "Cancelled"]))
                    }
                default:
                    break
                }
            }
            conn.start(queue: queue)
        }
    }

    private nonisolated func sendAll(_ data: Data, on conn: NWConnection) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            conn.send(content: data, completion: .contentProcessed { error in
                if let error { cont.resume(throwing: error) } else { cont.resume() }
            })
        }
    }

    private nonisolated func readExact(_ count: Int, from conn: NWConnection) async throws -> Data {
        guard count > 0 else { return Data() }
        var buffer = Data(capacity: count)
        while buffer.count < count {
            let needed = count - buffer.count
            let chunk: Data = try await withCheckedThrowingContinuation { cont in
                conn.receive(minimumIncompleteLength: 1, maximumLength: needed) { data, _, isComplete, error in
                    if let error {
                        cont.resume(throwing: error)
                    } else if let data, !data.isEmpty {
                        cont.resume(returning: data)
                    } else if isComplete {
                        cont.resume(throwing: NSError(domain: "DroidLink.Chunked", code: 3, userInfo: [NSLocalizedDescriptionKey: "EOF"]))
                    } else {
                        cont.resume(returning: Data())
                    }
                }
            }
            buffer.append(chunk)
        }
        return buffer
    }

    private nonisolated func readUInt16BE(from conn: NWConnection) async throws -> UInt16 {
        let d = try await readExact(2, from: conn)
        return d.withUnsafeBytes { UInt16(bigEndian: $0.loadUnaligned(as: UInt16.self)) }
    }

    private nonisolated func readInt32BE(from conn: NWConnection) async throws -> Int32 {
        let d = try await readExact(4, from: conn)
        return d.withUnsafeBytes { Int32(bigEndian: $0.loadUnaligned(as: Int32.self)) }
    }

    private nonisolated func readInt64BE(from conn: NWConnection) async throws -> Int64 {
        let d = try await readExact(8, from: conn)
        return d.withUnsafeBytes { Int64(bigEndian: $0.loadUnaligned(as: Int64.self)) }
    }
}

private final class ChunkWorkQueue: @unchecked Sendable {
    private let lock = NSLock()
    private var chunks: [ChunkSpec]
    private var cursor: Int = 0

    init(chunks: [ChunkSpec]) {
        self.chunks = chunks
    }

    func next() -> ChunkSpec? {
        lock.withLock {
            guard cursor < chunks.count else { return nil }
            let item = chunks[cursor]
            cursor += 1
            return item
        }
    }
}

private final class LockedBool: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    func setIfFalse() -> Bool {
        lock.withLock {
            if value { return false }
            value = true
            return true
        }
    }
}
