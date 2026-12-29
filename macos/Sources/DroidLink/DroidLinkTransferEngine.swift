import AppKit
import CryptoKit
import Darwin
import Foundation
import Network
import Security
import UniformTypeIdentifiers

/// UI model for a DroidLink AirDrop-grade file/folder transfer session (inbound or outbound).
struct ContinuityTransferJob: Identifiable, Equatable {
    enum Direction: String, Equatable {
        case outbound = "Sending"
        case inbound = "Incoming"
    }
    enum Status: Equatable {
        case waitingApproval
        case transferring
        case completed([URL])
        case cancelled
        case failed(String)
    }

    let id: String // sessionId
    var direction: Direction
    var peerName: String
    var fileNames: [String]
    var mimeTypes: [String] = []
    var previewBase64List: [String] = []
    var containsFolders: Bool = false
    var totalBytes: Int64
    var transferredBytes: Int64
    var bytesPerSecond: Int64 = 0
    var etaSeconds: Int? = nil
    var status: Status
    var sourceURLs: [URL] // kept for one-click Retry on outbound transfers!
    var startedAt: Date

    var fraction: Double {
        totalBytes > 0 ? min(1.0, Double(transferredBytes) / Double(totalBytes)) : 0
    }

    var isAwaitingUserAcceptance: Bool {
        direction == .inbound && status == .waitingApproval
    }

    var canRetry: Bool {
        guard direction == .outbound, !sourceURLs.isEmpty else { return false }
        switch status {
        case .failed, .cancelled: return true
        default: return false
        }
    }

    var summaryTitle: String {
        if fileNames.count == 1, let first = fileNames.first {
            return first
        }
        if containsFolders {
            return "\(fileNames.count) items (folder)"
        }
        return "\(fileNames.count) items"
    }

    var formattedSpeedAndETA: String {
        var parts: [String] = []
        if bytesPerSecond > 0 {
            let mbps = Double(bytesPerSecond) / (1024.0 * 1024.0)
            if mbps >= 1.0 {
                parts.append(String(format: "%.1f MB/s", mbps))
            } else {
                let kbps = Double(bytesPerSecond) / 1024.0
                parts.append(String(format: "%.0f KB/s", max(1, kbps)))
            }
        }
        if let eta = etaSeconds, eta > 0 {
            if eta >= 60 {
                parts.append("\(eta / 60)m \(eta % 60)s left")
            } else {
                parts.append("\(eta)s left")
            }
        }
        return parts.joined(separator: " · ")
    }
}

/// High-speed TLS TCP Binary File & Folder Transfer Engine (Mac ↔ Android, Wi-Fi & USB Tunnel)
/// with streaming SHA-256 verification, recursive folder streaming, byte-offset `.part` resume,
/// live EMA `MB/s` speed & ETA tracking, AirDrop Accept/Decline approval, and macOS quarantine tagging.
final class DroidLinkTransferEngine: @unchecked Sendable {

    var onListening: ((UInt16) -> Void)?
    var onJobUpdated: ((ContinuityTransferJob) -> Void)?
    var sendControlOffer: ((TransferOfferPayload) -> Void)?
    var sendControlDecision: ((TransferDecisionPayload) -> Void)?
    var sendControlCancel: ((TransferCancelPayload) -> Void)?
    var sendControlComplete: ((TransferCompletePayload) -> Void)?
    /// `[FEAT-18]` When true, reject non-private-LAN / non-loopback transfer targets.
    var lanOnlyStrictModeProvider: (@Sendable () -> Bool)?

    private let queue = DispatchQueue(label: "com.droidlink.transfers.tls", qos: .userInitiated)
    private let keychain: DroidLinkKeychain
    private var listener: NWListener?
    private var listeningPort: UInt16 = DroidLinkProtocol.defaultTransferPort

    private var outboundSessions: [String: OutboundSession] = [:]
    private var inboundSessions: [String: InboundSession] = [:]

    init(keychain: DroidLinkKeychain = .shared) {
        self.keychain = keychain
    }

    var port: Int {
        queue.sync { Int(listeningPort) }
    }

    func startServer() {
        queue.async { [self] in
            guard listener == nil,
                  let identityInfo = try? keychain.ensureIdentity(),
                  let secIdentity = sec_identity_create(identityInfo.secIdentity) else { return }

            let tls = DroidLinkSessionManager.makeTLSParameters(secIdentity: secIdentity, peerCertBox: nil, isServer: true)
            let tcp = NWProtocolTCP.Options()
            tcp.noDelay = true
            let params = NWParameters(tls: tls, tcp: tcp)
            params.includePeerToPeer = true
            params.allowLocalEndpointReuse = true

            // [FIX-2] Strictly bind dedicated transfer port (:47922), separate from control (:47921) & chunked (:47926).
            let preferredPort = NWEndpoint.Port(rawValue: DroidLinkProtocol.defaultTransferPort) ?? .any
            let created = (try? NWListener(using: params, on: preferredPort)) ?? (try? NWListener(using: params))
            guard let listener = created else { return }

            listener.newConnectionHandler = { [weak self] conn in
                self?.acceptInboundStream(conn)
            }
            listener.stateUpdateHandler = { [weak self, weak listener] state in
                guard let self, let listener, self.listener === listener else { return }
                if case .ready = state, let actual = listener.port?.rawValue {
                    self.listeningPort = actual
                    DispatchQueue.main.async { self.onListening?(actual) }
                }
            }
            self.listener = listener
            listener.start(queue: queue)
        }
    }

    func stop() {
        queue.async { [self] in
            listener?.cancel()
            listener = nil
            for s in outboundSessions.values { s.cancel() }
            for s in inboundSessions.values { s.cleanupPartialFiles() }
            outboundSessions.removeAll()
            inboundSessions.removeAll()
        }
    }

    // MARK: Outbound (Mac → Android, Multi-File + Recursive Folders)

    private struct ExpandedTransferItem {
        let fileURL: URL
        let relativeFolder: String?
    }

    private static func expandFilesAndFolders(_ roots: [URL]) -> (items: [ExpandedTransferItem], hasFolders: Bool) {
        var expanded: [ExpandedTransferItem] = []
        var hasFolders = false
        let fm = FileManager.default

        for root in roots where root.isFileURL {
            guard let vals = try? root.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey]),
                  vals.isSymbolicLink != true else { continue }

            if vals.isRegularFile == true {
                expanded.append(ExpandedTransferItem(fileURL: root, relativeFolder: nil))
            } else if vals.isDirectory == true {
                hasFolders = true
                let rootFolderName = QuickShareInbound.cleanFileName(root.lastPathComponent)
                let rootPath = root.standardizedFileURL.path
                guard let enumerator = fm.enumerator(
                    at: root,
                    includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey],
                    options: [.skipsHiddenFiles, .skipsPackageDescendants]
                ) else { continue }

                for case let childURL as URL in enumerator {
                    if expanded.count >= DroidLinkProtocol.maxFilesPerOffer { break }
                    guard let cVals = try? childURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                          cVals.isSymbolicLink != true,
                          cVals.isRegularFile == true else { continue }

                    let parentPath = childURL.deletingLastPathComponent().standardizedFileURL.path
                    var relSub = rootFolderName
                    if parentPath.hasPrefix(rootPath) {
                        let suffix = String(parentPath.dropFirst(rootPath.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                        if !suffix.isEmpty {
                            relSub = "\(rootFolderName)/\(suffix)"
                        }
                    }
                    expanded.append(ExpandedTransferItem(
                        fileURL: childURL,
                        relativeFolder: Validation.sanitizeRelativeFolder(relSub)
                    ))
                }
            }
            if expanded.count >= DroidLinkProtocol.maxFilesPerOffer { break }
        }
        return (expanded, hasFolders)
    }

    func startOutbound(urls: [URL], peerName: String, peerHost: String, peerTransferPort: Int) {
        let (expandedItems, hasFolders) = Self.expandFilesAndFolders(urls)
        guard !expandedItems.isEmpty else { return }

        DispatchQueue.global(qos: .userInitiated).async { [self] in
            var descriptors: [TransferFileDescriptor] = []
            var fileMap: [String: URL] = [:]
            var previews: [String] = []
            var totalBytes: Int64 = 0

            for item in expandedItems {
                let url = item.fileURL
                guard let sizeVal = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize,
                      let sha = Self.sha256OfFile(at: url) else { continue }
                let size = Int64(sizeVal)
                let cleanName = QuickShareInbound.cleanFileName(url.lastPathComponent)
                let ext = url.pathExtension
                let mime = UTType(filenameExtension: ext)?.preferredMIMEType ?? "application/octet-stream"
                let fid = UUID().uuidString

                var thumbB64: String? = nil
                if previews.count < 3, mime.hasPrefix("image/"), size <= 25 * 1024 * 1024 {
                    thumbB64 = Self.makeThumbnailBase64(for: url)
                    if let thumbB64 { previews.append(thumbB64) }
                }

                descriptors.append(TransferFileDescriptor(
                    fileId: fid,
                    name: cleanName,
                    size: size,
                    mimeType: mime,
                    sha256: sha,
                    relativePath: item.relativeFolder,
                    previewBase64: thumbB64
                ))
                fileMap[fid] = url
                totalBytes += size
            }
            guard !descriptors.isEmpty else { return }

            let sessionId = UUID().uuidString
            let secret = PairingQRCode.randomString(32, from: "ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnpqrstuvwxyz23456789")
            let offer = TransferOfferPayload(
                sessionId: sessionId,
                sessionSecret: secret,
                senderName: QuickShareReceiver.macName(),
                files: descriptors,
                totalBytes: totalBytes,
                transferPort: self.port
            )

            let job = ContinuityTransferJob(
                id: sessionId,
                direction: .outbound,
                peerName: peerName,
                fileNames: descriptors.map(\.name),
                mimeTypes: descriptors.map(\.mimeType),
                previewBase64List: previews,
                containsFolders: hasFolders,
                totalBytes: totalBytes,
                transferredBytes: 0,
                status: .waitingApproval,
                sourceURLs: urls.filter(\.isFileURL),
                startedAt: Date()
            )

            queue.async { [self] in
                outboundSessions[sessionId] = OutboundSession(
                    offer: offer,
                    fileURLs: fileMap,
                    peerHost: peerHost,
                    defaultPeerPort: peerTransferPort,
                    job: job
                )
                emit(job)
                DispatchQueue.main.async { self.sendControlOffer?(offer) }

                // Prevent indefinite "Sending..." / waitingApproval hang if offer is dropped or peer unreachable
                queue.asyncAfter(deadline: .now() + 15) { [weak self] in
                    guard let self, let pending = self.outboundSessions[sessionId] else { return }
                    if case .waitingApproval = pending.job.status, !pending.isCancelled {
                        self.failOutbound(
                            sessionId: sessionId,
                            reason: "No response from Android within 15s — verify Wi-Fi connection and retry."
                        )
                    }
                }
            }
        }
    }

    func handlePeerDecision(_ decision: TransferDecisionPayload, usbActive: Bool) {
        queue.async { [self] in
            guard let session = outboundSessions[decision.sessionId] else { return }
            guard decision.accepted else {
                session.job.status = .failed(decision.reason ?? "Declined on Android")
                emit(session.job)
                outboundSessions.removeValue(forKey: decision.sessionId)
                return
            }
            session.job.status = .transferring
            emit(session.job)

            var candidates: [(host: String, port: Int)] = []
            if usbActive {
                candidates.append(("127.0.0.1", DroidLinkProtocol.usbForwardedTransferPort))
            }
            if !session.peerHost.isEmpty, session.peerHost != "127.0.0.1" {
                let wifiPort = decision.transferPort == DroidLinkProtocol.usbForwardedTransferPort
                    ? Int(DroidLinkProtocol.defaultTransferPort)
                    : decision.transferPort
                candidates.append((session.peerHost, wifiPort))
                if wifiPort != session.defaultPeerPort, session.defaultPeerPort != DroidLinkProtocol.usbForwardedTransferPort {
                    candidates.append((session.peerHost, session.defaultPeerPort))
                }
            } else if !usbActive {
                candidates.append((session.peerHost, decision.transferPort))
            }
            streamOutboundFiles(session: session, candidates: candidates)
        }
    }

    private func streamOutboundFiles(session: OutboundSession, candidates: [(host: String, port: Int)]) {
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let lanOnlyStrict = self.lanOnlyStrictModeProvider?() ?? false
            let validCandidates = candidates.filter { candidate in
                guard Validation.isValidPort(candidate.port) else { return false }
                if lanOnlyStrict {
                    return candidate.host == "127.0.0.1" || Validation.isPrivateLANIPv4(candidate.host)
                }
                return Validation.isLoopbackOrPrivateLANIPv4(candidate.host)
            }
            guard !validCandidates.isEmpty,
                  let identityInfo = try? keychain.ensureIdentity(),
                  let secIdentity = sec_identity_create(identityInfo.secIdentity) else {
                let msg = lanOnlyStrict
                    ? "Blocked by LAN-Only Strict Mode — no local LAN or USB transfer address available"
                    : "No valid local Wi-Fi transfer address for Android"
                failOutbound(sessionId: session.offer.sessionId, reason: msg)
                return
            }

            var cumulativeSent: Int64 = 0
            var lastFailureReason = "Transfer timed out (10s) — verify Android is reachable on Wi-Fi"
            for descriptor in session.offer.files {
                if session.isCancelled { return }
                guard let fileURL = session.fileURLs[descriptor.fileId] else { continue }
                var ok = false
                for candidate in validCandidates {
                    let maxAttempts = candidate.host == "127.0.0.1" ? 1 : 2
                    for attempt in 1...maxAttempts {
                        if session.isCancelled { return }
                        let beforeFile = cumulativeSent
                        let result = sendSingleFileBlocking(
                            fileURL: fileURL,
                            descriptor: descriptor,
                            session: session,
                            host: candidate.host,
                            port: candidate.port,
                            secIdentity: secIdentity,
                            cumulativeSent: &cumulativeSent
                        )
                        if result.ok {
                            ok = true
                            break
                        }
                        if let reason = result.errorReason {
                            lastFailureReason = reason
                        }
                        cumulativeSent = beforeFile
                        if attempt < maxAttempts && !session.isCancelled {
                            Thread.sleep(forTimeInterval: 0.25 * Double(attempt))
                        }
                    }
                    if ok { break }
                }
                if !ok {
                    if !session.isCancelled {
                        failOutbound(sessionId: session.offer.sessionId, reason: lastFailureReason)
                    }
                    return
                }
            }

            queue.async { [self] in
                guard let current = outboundSessions.removeValue(forKey: session.offer.sessionId) else { return }
                current.job.transferredBytes = current.job.totalBytes
                current.job.etaSeconds = 0
                current.job.status = .completed(Array(current.fileURLs.values))
                emit(current.job)
                let complete = TransferCompletePayload(sessionId: session.offer.sessionId, verifiedCount: session.offer.files.count)
                DispatchQueue.main.async { self.sendControlComplete?(complete) }
            }
        }
    }

    private func sendSingleFileBlocking(
        fileURL: URL,
        descriptor: TransferFileDescriptor,
        session: OutboundSession,
        host: String,
        port: Int,
        secIdentity: sec_identity_t,
        cumulativeSent: inout Int64
    ) -> (ok: Bool, errorReason: String?) {
        guard let reader = try? FileHandle(forReadingFrom: fileURL),
              let nwPort = NWEndpoint.Port(rawValue: UInt16(port)) else {
            return (false, "Cannot open source file \(descriptor.name)")
        }
        defer { try? reader.close() }

        let certBox = PeerCertBox()
        let tls = DroidLinkSessionManager.makeTLSParameters(secIdentity: secIdentity, peerCertBox: certBox, isServer: false)
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = host == "127.0.0.1" ? 3 : 10
        let params = NWParameters(tls: tls, tcp: tcp)
        params.allowLocalEndpointReuse = true
        let conn = NWConnection(to: .hostPort(host: NWEndpoint.Host(host), port: nwPort), using: params)
        session.setActiveConnection(conn)

        let readySem = DispatchSemaphore(value: 0)
        var connected = false
        let connectTimeoutSec: Double = host == "127.0.0.1" ? 2.5 : 10.0
        conn.stateUpdateHandler = { state in
            switch state {
            case .ready:
                connected = true
                readySem.signal()
            case .failed, .cancelled:
                readySem.signal()
            default:
                break
            }
        }
        conn.start(queue: DispatchQueue.global(qos: .userInitiated))
        if readySem.wait(timeout: .now() + connectTimeoutSec) == .timedOut || !connected {
            conn.cancel()
            return (false, "Timed out connecting to \(host):\(port) (\(Int(connectTimeoutSec))s)")
        }

        // Verify peer cert is in our Keychain trusted store!
        guard let peerFp = certBox.fingerprint, keychain.isTrusted(fingerprint: peerFp) != nil else {
            conn.cancel()
            return (false, "Peer certificate trust verification failed")
        }

        let header = BinaryStreamHeader(
            sessionId: session.offer.sessionId,
            sessionSecret: session.offer.sessionSecret,
            fileId: descriptor.fileId,
            name: descriptor.name,
            size: descriptor.size,
            sha256: descriptor.sha256,
            offset: 0,
            relativePath: descriptor.relativePath
        )
        guard let headerJSON = try? JSONEncoder().encode(header) else {
            conn.cancel()
            return (false, "Failed to encode transfer header")
        }
        var lengthPrefix = Data([
            UInt8((headerJSON.count >> 24) & 0xFF),
            UInt8((headerJSON.count >> 16) & 0xFF),
            UInt8((headerJSON.count >> 8) & 0xFF),
            UInt8(headerJSON.count & 0xFF),
        ])
        lengthPrefix.append(headerJSON)

        guard Self.sendSync(conn, data: lengthPrefix),
              let readyByte = Self.receiveExactSync(conn, length: 1)?.first else {
            conn.cancel()
            return (false, "Socket write/handshake timed out (10s) to \(host):\(port)")
        }
        var startOffset: Int64 = 0
        if readyByte == DroidLinkProtocol.BinaryStatus.resumeOffset.rawValue {
            guard let offData = Self.receiveExactSync(conn, length: 8), offData.count == 8 else {
                conn.cancel()
                return (false, "Resume offset read timed out (10s)")
            }
            var rawOff: UInt64 = 0
            for b in offData { rawOff = (rawOff << 8) | UInt64(b) }
            startOffset = min(Int64(bitPattern: rawOff), descriptor.size)
            if startOffset > 0 {
                try? reader.seek(toOffset: UInt64(startOffset))
                cumulativeSent += startOffset
            }
        } else if readyByte != DroidLinkProtocol.BinaryStatus.ready.rawValue {
            conn.cancel()
            return (false, "Peer rejected file stream (\(descriptor.name))")
        }

        var remaining = descriptor.size - startOffset
        var lastReport = Date.distantPast
        while remaining > 0 {
            if session.isCancelled {
                conn.cancel()
                return (false, "Cancelled")
            }
            let chunkLen = Int(min(Int64(DroidLinkProtocol.fileChunkSize), remaining))
            guard let chunk = try? reader.read(upToCount: chunkLen), !chunk.isEmpty else {
                conn.cancel()
                return (false, "Local file read error for \(descriptor.name)")
            }
            guard Self.sendSync(conn, data: chunk) else {
                conn.cancel()
                return (false, "Socket write timed out (10s) while sending \(descriptor.name)")
            }
            remaining -= Int64(chunk.count)
            cumulativeSent += Int64(chunk.count)

            let now = Date()
            if now.timeIntervalSince(lastReport) >= 0.12 || remaining == 0 {
                lastReport = now
                let totalNow = cumulativeSent
                queue.async { [self] in
                    if let s = outboundSessions[session.offer.sessionId] {
                        let (speed, eta) = s.speedTracker.sample(currentBytes: totalNow)
                        s.job.transferredBytes = totalNow
                        s.job.bytesPerSecond = speed
                        s.job.etaSeconds = eta
                        emit(s.job)
                    }
                }
            }
        }

        let statusByte = Self.receiveExactSync(conn, length: 1)?.first
        conn.cancel()
        if statusByte == DroidLinkProtocol.BinaryStatus.verifiedOK.rawValue {
            return (true, nil)
        }
        return (false, "SHA-256 verification failed or confirmation timed out for \(descriptor.name)")
    }

    private func failOutbound(sessionId: String, reason: String) {
        queue.async { [self] in
            guard let s = outboundSessions.removeValue(forKey: sessionId) else { return }
            s.job.status = .failed(reason)
            s.job.bytesPerSecond = 0
            s.job.etaSeconds = nil
            emit(s.job)
        }
    }

    // MARK: Inbound (Android → Mac Downloads with AirDrop Approval, Folder Preservation, SHA-256 & Quarantine)

    func handleInboundOffer(_ offer: TransferOfferPayload, autoAcceptTrusted: Bool = true) {
        queue.async { [self] in
            guard offer.files.count > 0, offer.files.count <= DroidLinkProtocol.maxFilesPerOffer,
                  let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first else {
                let reject = TransferDecisionPayload(sessionId: offer.sessionId, accepted: false, reason: "Invalid offer", transferPort: Int(listeningPort))
                DispatchQueue.main.async { self.sendControlDecision?(reject) }
                return
            }

            if let free = try? downloads.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
                .volumeAvailableCapacityForImportantUsage, free < offer.totalBytes + 50_000_000 {
                let reject = TransferDecisionPayload(sessionId: offer.sessionId, accepted: false, reason: "Insufficient disk space on Mac", transferPort: Int(listeningPort))
                DispatchQueue.main.async { self.sendControlDecision?(reject) }
                return
            }

            let previews = offer.files.compactMap(\.previewBase64).filter { $0.count <= 48_000 }.prefix(4)
            let hasFolders = offer.files.contains { ($0.relativePath ?? "").isEmpty == false }

            let job = ContinuityTransferJob(
                id: offer.sessionId,
                direction: .inbound,
                peerName: QuickShareInbound.cleanLabel(offer.senderName, fallback: "Android Phone"),
                fileNames: offer.files.map { QuickShareInbound.cleanFileName($0.name) },
                mimeTypes: offer.files.map(\.mimeType),
                previewBase64List: Array(previews),
                containsFolders: hasFolders,
                totalBytes: offer.totalBytes,
                transferredBytes: 0,
                status: autoAcceptTrusted ? .transferring : .waitingApproval,
                sourceURLs: [],
                startedAt: Date()
            )
            inboundSessions[offer.sessionId] = InboundSession(offer: offer, saveFolder: downloads, accepted: autoAcceptTrusted, job: job)
            emit(job)

            if autoAcceptTrusted {
                let accept = TransferDecisionPayload(sessionId: offer.sessionId, accepted: true, reason: nil, transferPort: Int(listeningPort))
                DispatchQueue.main.async { self.sendControlDecision?(accept) }
            }
        }
    }

    func acceptInboundSession(_ sessionId: String) {
        queue.async { [self] in
            guard let s = inboundSessions[sessionId], !s.accepted else { return }
            s.accepted = true
            s.job.status = .transferring
            emit(s.job)
            let accept = TransferDecisionPayload(sessionId: sessionId, accepted: true, reason: nil, transferPort: Int(listeningPort))
            DispatchQueue.main.async { self.sendControlDecision?(accept) }
        }
    }

    func declineInboundSession(_ sessionId: String) {
        queue.async { [self] in
            guard let s = inboundSessions.removeValue(forKey: sessionId) else { return }
            s.cleanupPartialFiles()
            s.job.status = .cancelled
            emit(s.job)
            let reject = TransferDecisionPayload(sessionId: sessionId, accepted: false, reason: "Declined on Mac", transferPort: Int(listeningPort))
            DispatchQueue.main.async { self.sendControlDecision?(reject) }
        }
    }

    func cancelSession(_ sessionId: String) {
        queue.async { [self] in
            if let out = outboundSessions.removeValue(forKey: sessionId) {
                out.cancel()
                out.job.status = .cancelled
                out.job.bytesPerSecond = 0
                out.job.etaSeconds = nil
                emit(out.job)
                DispatchQueue.main.async { self.sendControlCancel?(TransferCancelPayload(sessionId: sessionId, reason: "Cancelled on Mac")) }
            }
            if let inb = inboundSessions.removeValue(forKey: sessionId) {
                let wasWaiting = !inb.accepted
                inb.cleanupPartialFiles()
                inb.job.status = .cancelled
                inb.job.bytesPerSecond = 0
                inb.job.etaSeconds = nil
                emit(inb.job)
                if wasWaiting {
                    let reject = TransferDecisionPayload(sessionId: sessionId, accepted: false, reason: "Declined on Mac", transferPort: Int(listeningPort))
                    DispatchQueue.main.async { self.sendControlDecision?(reject) }
                } else {
                    DispatchQueue.main.async { self.sendControlCancel?(TransferCancelPayload(sessionId: sessionId, reason: "Cancelled on Mac")) }
                }
            }
        }
    }

    func handleRemoteCancel(_ cancel: TransferCancelPayload) {
        queue.async { [self] in
            if let out = outboundSessions.removeValue(forKey: cancel.sessionId) {
                out.cancel()
                out.job.status = .cancelled
                out.job.bytesPerSecond = 0
                out.job.etaSeconds = nil
                emit(out.job)
            }
            if let inb = inboundSessions.removeValue(forKey: cancel.sessionId) {
                inb.cleanupPartialFiles()
                inb.job.status = .cancelled
                inb.job.bytesPerSecond = 0
                inb.job.etaSeconds = nil
                emit(inb.job)
            }
        }
    }

    private func acceptInboundStream(_ conn: NWConnection) {
        let workerQueue = DispatchQueue(label: "com.droidlink.inbound.file.\(UUID().uuidString)", qos: .userInitiated)
        let readySem = DispatchSemaphore(value: 0)
        var ok = false
        conn.stateUpdateHandler = { state in
            switch state {
            case .ready:
                ok = true
                readySem.signal()
            case .failed, .cancelled:
                readySem.signal()
            default:
                break
            }
        }
        conn.start(queue: workerQueue)

        DispatchQueue.global(qos: .userInitiated).async { [self] in
            guard readySem.wait(timeout: .now() + 10) != .timedOut, ok else {
                conn.cancel()
                return
            }
            receiveSingleInboundStreamBlocking(conn)
        }
    }

    private func receiveSingleInboundStreamBlocking(_ conn: NWConnection) {
        defer { conn.cancel() }
        guard let peerFp = DroidLinkSessionManager.extractPeerFingerprintFromMetadata(conn),
              keychain.isTrusted(fingerprint: peerFp) != nil else {
            return
        }
        guard let lenBytes = Self.receiveExactSync(conn, length: 4) else { return }
        let headerLen = lenBytes.reduce(0) { ($0 << 8) | Int($1) }
        guard headerLen > 0, headerLen <= DroidLinkProtocol.maxTransferHeaderBytes,
              let headerData = Self.receiveExactSync(conn, length: headerLen),
              let header = try? JSONDecoder().decode(BinaryStreamHeader.self, from: headerData),
              Validation.isValidSHA256Hex(header.sha256) else {
            _ = Self.sendSync(conn, data: Data([DroidLinkProtocol.BinaryStatus.rejected.rawValue]))
            return
        }

        // Validate session + secret + descriptor + subfolder containment on session queue!
        let lookup: (session: InboundSession, expected: TransferFileDescriptor, destDir: URL, tempURL: URL, finalName: String)? = queue.sync {
            guard let session = inboundSessions[header.sessionId],
                  session.accepted,
                  session.offer.sessionSecret == header.sessionSecret,
                  let desc = session.offer.files.first(where: { $0.fileId == header.fileId }),
                  desc.size == header.size,
                  desc.sha256.caseInsensitiveCompare(header.sha256) == .orderedSame else {
                return nil
            }
            let baseRoot = session.saveFolder.standardizedFileURL
            var destDir = baseRoot
            if let rel = Validation.sanitizeRelativeFolder(header.relativePath ?? desc.relativePath) {
                let candidate = baseRoot.appendingPathComponent(rel, isDirectory: true).standardizedFileURL
                guard candidate.path.hasPrefix(baseRoot.path + "/") else { return nil }
                try? FileManager.default.createDirectory(at: candidate, withIntermediateDirectories: true)
                destDir = candidate
            }
            let clean = QuickShareInbound.cleanFileName(desc.name)
            let temp = destDir.appendingPathComponent(".droidlink-\(desc.sha256.prefix(32).lowercased()).part")
            session.registerTempFile(temp)
            return (session, desc, destDir, temp, clean)
        }

        guard let info = lookup else {
            _ = Self.sendSync(conn, data: Data([DroidLinkProtocol.BinaryStatus.rejected.rawValue]))
            return
        }

        // Support deterministic `.part` resume offset if a partial chunk exists from a prior blipped stream!
        var existingOffset: Int64 = 0
        var hasher = SHA256()
        if let existingSize = (try? info.tempURL.resourceValues(forKeys: [.fileSizeKey]))?.fileSize,
           existingSize > 0, Int64(existingSize) < info.expected.size,
           let prevReader = try? FileHandle(forReadingFrom: info.tempURL) {
            var left = existingSize
            while left > 0, let chunk = try? prevReader.read(upToCount: min(left, DroidLinkProtocol.fileChunkSize)), !chunk.isEmpty {
                hasher.update(data: chunk)
                left -= chunk.count
            }
            try? prevReader.close()
            if left == 0 {
                existingOffset = Int64(existingSize)
            } else {
                hasher = SHA256()
                try? FileManager.default.removeItem(at: info.tempURL)
            }
        } else {
            try? FileManager.default.removeItem(at: info.tempURL)
        }

        let openFlags: Int32 = existingOffset > 0
            ? (O_WRONLY | O_APPEND | O_NOFOLLOW)
            : (O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW)
        let fd = Darwin.open(info.tempURL.path, openFlags, 0o600)
        guard fd >= 0 else {
            _ = Self.sendSync(conn, data: Data([DroidLinkProtocol.BinaryStatus.rejected.rawValue]))
            return
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)

        if existingOffset > 0 {
            var resumeMsg = Data([DroidLinkProtocol.BinaryStatus.resumeOffset.rawValue])
            let u64 = UInt64(bitPattern: existingOffset)
            for shift in stride(from: 56, through: 0, by: -8) {
                resumeMsg.append(UInt8((u64 >> shift) & 0xFF))
            }
            guard Self.sendSync(conn, data: resumeMsg) else {
                try? handle.close()
                return
            }
            let resumedBytes = existingOffset
            queue.async { [self] in
                if let s = inboundSessions[header.sessionId] {
                    s.job.transferredBytes = min(s.job.totalBytes, s.job.transferredBytes + resumedBytes)
                    emit(s.job)
                }
            }
        } else {
            guard Self.sendSync(conn, data: Data([DroidLinkProtocol.BinaryStatus.ready.rawValue])) else {
                try? handle.close()
                try? FileManager.default.removeItem(at: info.tempURL)
                return
            }
        }

        var remaining = info.expected.size - existingOffset
        var lastReport = Date.distantPast

        while remaining > 0 {
            let ask = Int(min(Int64(DroidLinkProtocol.fileChunkSize), remaining))
            guard let chunk = Self.receiveUpToSync(conn, maxLength: ask), !chunk.isEmpty else {
                try? handle.close()
                return
            }
            do {
                try handle.write(contentsOf: chunk)
            } catch {
                try? handle.close()
                try? FileManager.default.removeItem(at: info.tempURL)
                return
            }
            hasher.update(data: chunk)
            remaining -= Int64(chunk.count)

            let now = Date()
            let delta = Int64(chunk.count)
            let shouldEmit = now.timeIntervalSince(lastReport) >= 0.12 || remaining == 0
            if shouldEmit { lastReport = now }
            queue.async { [self] in
                guard let s = inboundSessions[header.sessionId] else { return }
                s.job.transferredBytes = min(s.job.totalBytes, s.job.transferredBytes + delta)
                if shouldEmit {
                    let (speed, eta) = s.speedTracker.sample(currentBytes: s.job.transferredBytes)
                    s.job.bytesPerSecond = speed
                    s.job.etaSeconds = eta
                    emit(s.job)
                }
            }
        }
        try? handle.close()

        let actualHash = hasher.finalize().map { String(format: "%02X", $0) }.joined()
        guard actualHash.caseInsensitiveCompare(info.expected.sha256) == .orderedSame else {
            try? FileManager.default.removeItem(at: info.tempURL)
            _ = Self.sendSync(conn, data: Data([DroidLinkProtocol.BinaryStatus.hashMismatch.rawValue]))
            return
        }

        // Atomically move verified `.part` into collision-free name in Downloads (or subfolder)!
        let savedURL: URL? = queue.sync {
            guard let s = inboundSessions[header.sessionId] else {
                try? FileManager.default.removeItem(at: info.tempURL)
                return nil
            }
            let existing = (try? FileManager.default.contentsOfDirectory(atPath: info.destDir.path)) ?? []
            var taken = Set(existing.map { $0.lowercased() })
            for _ in 0..<20 {
                let free = FileTransfers.freeName(for: info.finalName, taken: &taken)
                let dest = info.destDir.appendingPathComponent(free)
                if link(info.tempURL.path, dest.path) == 0 {
                    unlink(info.tempURL.path)
                    Self.applyQuarantine(to: dest)
                    s.recordCompletedFile(dest, temp: info.tempURL)
                    return dest
                }
            }
            try? FileManager.default.removeItem(at: info.tempURL)
            return nil
        }

        guard savedURL != nil else {
            _ = Self.sendSync(conn, data: Data([DroidLinkProtocol.BinaryStatus.rejected.rawValue]))
            return
        }

        _ = Self.sendSync(conn, data: Data([DroidLinkProtocol.BinaryStatus.verifiedOK.rawValue]))

        queue.async { [self] in
            guard let s = inboundSessions[header.sessionId],
                  s.savedFiles.count == s.offer.files.count else { return }
            inboundSessions.removeValue(forKey: header.sessionId)
            s.job.transferredBytes = s.job.totalBytes
            s.job.etaSeconds = 0
            s.job.status = .completed(s.savedFiles)
            emit(s.job)
        }
    }

    private func emit(_ job: ContinuityTransferJob) {
        DispatchQueue.main.async { self.onJobUpdated?(job) }
    }

    // MARK: Helpers

    static func sha256OfFile(at url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try? handle.read(upToCount: 256 * 1024), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02X", $0) }.joined()
    }

    private static func makeThumbnailBase64(for url: URL) -> String? {
        guard let src = NSImage(contentsOf: url) else { return nil }
        let targetSize = NSSize(width: 56, height: 56)
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 56,
            pixelsHigh: 56,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )
        guard let rep else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        src.draw(in: NSRect(origin: .zero, size: targetSize),
                 from: NSRect(origin: .zero, size: src.size),
                 operation: .copy,
                 fraction: 1.0)
        NSGraphicsContext.restoreGraphicsState()
        guard let jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.65]),
              jpeg.count <= 24_000 else { return nil }
        return jpeg.base64EncodedString()
    }

    private static func applyQuarantine(to url: URL) {
        var values = URLResourceValues()
        values.quarantineProperties = [
            "LSQuarantineType": "LSQuarantineTypeOtherDownload",
            "LSQuarantineAgentName": "DroidLink",
        ]
        var mutable = url
        try? mutable.setResourceValues(values)
    }

    private static func sendSync(_ conn: NWConnection, data: Data) -> Bool {
        let sem = DispatchSemaphore(value: 0)
        var succeeded = false
        conn.send(content: data, completion: .contentProcessed { err in
            succeeded = (err == nil)
            sem.signal()
        })
        if sem.wait(timeout: .now() + 10) == .timedOut {
            conn.cancel()
            return false
        }
        return succeeded
    }

    private static func receiveExactSync(_ conn: NWConnection, length: Int) -> Data? {
        var accumulated = Data()
        while accumulated.count < length {
            let need = length - accumulated.count
            guard let chunk = receiveUpToSync(conn, maxLength: need), !chunk.isEmpty else { return nil }
            accumulated.append(chunk)
        }
        return accumulated
    }

    private static func receiveUpToSync(_ conn: NWConnection, maxLength: Int) -> Data? {
        let sem = DispatchSemaphore(value: 0)
        var result: Data?
        conn.receive(minimumIncompleteLength: 1, maximumLength: maxLength) { data, _, _, err in
            if err == nil { result = data }
            sem.signal()
        }
        if sem.wait(timeout: .now() + 10) == .timedOut {
            conn.cancel()
            return nil
        }
        return result
    }
}

private final class TransferSpeedTracker {
    private let totalBytes: Int64
    private var lastSampleAt = Date()
    private var lastBytes: Int64 = 0
    private var emaSpeedBps: Double = 0

    init(totalBytes: Int64) {
        self.totalBytes = totalBytes
    }

    func sample(currentBytes: Int64) -> (Int64, Int?) {
        let now = Date()
        let dt = now.timeIntervalSince(lastSampleAt)
        if dt >= 0.1 {
            let delta = max(0, currentBytes - lastBytes)
            let inst = Double(delta) / dt
            emaSpeedBps = emaSpeedBps <= 1.0 ? inst : (0.35 * inst + 0.65 * emaSpeedBps)
            lastSampleAt = now
            lastBytes = currentBytes
        }
        let speed = Int64(max(0, emaSpeedBps))
        let remaining = max(0, totalBytes - currentBytes)
        let eta: Int? = (speed > 1024 && remaining > 0) ? max(1, Int(remaining / speed)) : (remaining == 0 ? 0 : nil)
        return (speed, eta)
    }
}

private final class OutboundSession: @unchecked Sendable {
    let offer: TransferOfferPayload
    let fileURLs: [String: URL]
    let peerHost: String
    let defaultPeerPort: Int
    var job: ContinuityTransferJob
    let speedTracker: TransferSpeedTracker

    private let lock = NSLock()
    private var cancelled = false
    private var activeConn: NWConnection?

    init(offer: TransferOfferPayload, fileURLs: [String: URL], peerHost: String, defaultPeerPort: Int, job: ContinuityTransferJob) {
        self.offer = offer
        self.fileURLs = fileURLs
        self.peerHost = peerHost
        self.defaultPeerPort = defaultPeerPort
        self.job = job
        self.speedTracker = TransferSpeedTracker(totalBytes: offer.totalBytes)
    }

    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }

    func setActiveConnection(_ conn: NWConnection) {
        lock.lock()
        activeConn = conn
        let stop = cancelled
        lock.unlock()
        if stop { conn.cancel() }
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let c = activeConn
        lock.unlock()
        c?.cancel()
    }
}

private final class InboundSession {
    let offer: TransferOfferPayload
    let saveFolder: URL
    var accepted: Bool
    var job: ContinuityTransferJob
    let speedTracker: TransferSpeedTracker
    private(set) var tempFiles: Set<URL> = []
    private(set) var savedFiles: [URL] = []

    init(offer: TransferOfferPayload, saveFolder: URL, accepted: Bool, job: ContinuityTransferJob) {
        self.offer = offer
        self.saveFolder = saveFolder
        self.accepted = accepted
        self.job = job
        self.speedTracker = TransferSpeedTracker(totalBytes: offer.totalBytes)
    }

    func registerTempFile(_ url: URL) { tempFiles.insert(url) }

    func recordCompletedFile(_ finalURL: URL, temp: URL) {
        tempFiles.remove(temp)
        savedFiles.append(finalURL)
    }

    func cleanupPartialFiles() {
        for url in tempFiles {
            try? FileManager.default.removeItem(at: url)
        }
        tempFiles.removeAll()
    }
}
