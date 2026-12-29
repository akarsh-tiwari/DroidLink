// Built with DroidLink by Vaibhav Tripathi.

import CryptoKit
import Foundation
import Network

/// A nearby Android device advertising Google Quick Share / Nearby Share (`_FC9F5ED42C8A._tcp`)
/// on the local network — does NOT require DroidLink to be installed on Android (`FEAT-2`).
public struct QuickShareNearbyDevice: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let serviceName: String
    public let displayName: String
    public let deviceKindRaw: Int
    public let endpointHost: String?
    public let endpointPort: UInt16?
    public let discoveredAt: Date

    public init(
        id: String,
        serviceName: String,
        displayName: String,
        deviceKindRaw: Int = 1,
        endpointHost: String? = nil,
        endpointPort: UInt16? = nil,
        discoveredAt: Date = Date()
    ) {
        self.id = id
        self.serviceName = serviceName
        self.displayName = displayName
        self.deviceKindRaw = deviceKindRaw
        self.endpointHost = endpointHost
        self.endpointPort = endpointPort
        self.discoveredAt = discoveredAt
    }

    public var kindLabel: String {
        switch deviceKindRaw {
        case 1: return "Phone"
        case 2: return "Tablet"
        case 3: return "Computer"
        case 5: return "Foldable"
        default: return "Android Device"
        }
    }

    /// Parses a Bonjour TXT record `n` value (`EndpointInfo` URL-safe base64) into a display name & device kind.
    public static func parseEndpointInfoBase64(_ encodedN: String) -> (name: String, kindRaw: Int)? {
        guard let raw = Data(urlSafeBase64: encodedN),
              let info = EndpointInfo(raw) else { return nil }
        let cleaned = QuickShareInbound.cleanLabel(info.name, fallback: "Android Device")
        return (cleaned, info.kind.rawValue)
    }
}

/// Lifecycle state of an outbound Quick Share session (Mac → Any Android device).
public enum QuickShareOutboundState: Equatable, Sendable {
    case idle
    case browsing
    case connecting(deviceName: String)
    case awaitingAcceptance(deviceName: String, pinCode: String)
    case transferring(deviceName: String, pinCode: String, bytesSent: Int64, totalBytes: Int64)
    case completed(deviceName: String, fileCount: Int)
    case rejected(deviceName: String, reason: String)
    case failed(String)

    public var pinCode: String? {
        switch self {
        case .awaitingAcceptance(_, let pin), .transferring(_, let pin, _, _):
            return pin
        default:
            return nil
        }
    }
}

/// Pure, testable outbound Quick Share client session executing Google Nearby Share's UKEY2
/// key exchange, 4-digit PIN derivation, paired-key exchange, introduction offer, and
/// AES-256-CBC + HMAC-SHA256 encrypted file streaming over an `NWConnection`.
final class QuickShareOutboundSession: @unchecked Sendable {

    struct Callbacks: Sendable {
        var onState: @Sendable (QuickShareOutboundState) -> Void
    }

    private enum Stage {
        case connecting
        case serverInit
        case connectionResponse
        case awaitingAnswer
        case sendingFiles
        case closed
    }

    private let connection: NWConnection
    private let queue: DispatchQueue
    private let senderName: String
    private let targetDeviceName: String
    private let files: [URL]
    private let callbacks: Callbacks

    private var stage: Stage = .connecting
    private var handshake = QuickShareHandshake()
    private var clientInit = Data()
    private var clientFinish = Data()
    private var channel: SecureChannel?
    private var pinCode: String = ""
    private var offeredPayloads: [(id: Int64, url: URL, size: Int64)] = []
    private var totalBytes: Int64 = 0
    private var incomingMessages: [Int64: Data] = [:]
    private var sentIntroduction = false

    init(
        connection: NWConnection,
        queue: DispatchQueue,
        senderName: String,
        targetDeviceName: String,
        files: [URL],
        callbacks: Callbacks
    ) {
        self.connection = connection
        self.queue = queue
        self.senderName = senderName
        self.targetDeviceName = targetDeviceName
        self.files = files
        self.callbacks = callbacks
    }

    func start() {
        queue.async { [self] in
            do {
                try prepareFileOffers()
            } catch {
                fail("Unable to read selected files: \(error.localizedDescription)")
                return
            }

            callbacks.onState(.connecting(deviceName: targetDeviceName))
            connection.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    self.beginHandshake()
                case .failed(let err):
                    self.fail("Quick Share connection failed: \(err.localizedDescription)")
                case .cancelled:
                    if self.stage != .closed {
                        self.fail("Quick Share transfer cancelled")
                    }
                default:
                    break
                }
            }
            connection.start(queue: queue)
        }
    }

    func cancel() {
        queue.async { [self] in
            guard stage != .closed else { return }
            if channel != nil {
                try? sendSharing(.cancel)
                try? sendSecure(.disconnection)
            }
            stage = .closed
            connection.cancel()
            callbacks.onState(.rejected(deviceName: targetDeviceName, reason: "Cancelled on Mac"))
        }
    }

    // MARK: - UKEY2 Client Handshake + Nearby Share Wire State Machine

    private func prepareFileOffers() throws {
        var prepared: [(id: Int64, url: URL, size: Int64)] = []
        var sum: Int64 = 0
        for url in files {
            let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
            let size = (attrs[.size] as? Int64) ?? 0
            let payloadId = Int64.random(in: 1_000_000...Int64.max)
            prepared.append((payloadId, url, size))
            sum += size
        }
        guard !prepared.isEmpty else {
            throw NSError(domain: "DroidLink.QuickShareSender", code: 1, userInfo: [NSLocalizedDescriptionKey: "No files selected"])
        }
        offeredPayloads = prepared
        totalBytes = sum
    }

    private func beginHandshake() {
        let endpointId = Self.randomEndpointId()
        let info = EndpointInfo(name: senderName, kind: .computer).encoded
        sendRaw(OfflineFrame.connectionRequest(endpointID: endpointId, info: info).encoded)

        clientFinish = Ukey2.clientFinish(publicKey: handshake.publicKeyMessage)
        let commitment = Data(SHA512.hash(data: clientFinish))
        clientInit = Ukey2.clientInit(random: Data.random(32), commitment: commitment)
        sendRaw(clientInit)

        stage = .serverInit
        receiveFrame()
    }

    private func receiveFrame() {
        connection.receive(minimumIncompleteLength: 4, maximumLength: 4) { [weak self] data, _, _, error in
            guard let self, self.stage != .closed else { return }
            guard let data, data.count == 4, error == nil else {
                return self.fail("Quick Share peer disconnected")
            }
            let length = data.reduce(0) { ($0 << 8) | Int($1) }
            guard length > 0, length <= QuickShareInbound.Limits.frame else {
                return self.fail("Invalid Quick Share frame length")
            }
            self.connection.receive(minimumIncompleteLength: length, maximumLength: length) { [weak self] body, _, _, error in
                guard let self, self.stage != .closed else { return }
                guard let body, body.count == length, error == nil else {
                    return self.fail("Quick Share stream interrupted")
                }
                self.handleFrame(body)
                if self.stage != .closed {
                    self.receiveFrame()
                }
            }
        }
    }

    private func handleFrame(_ frame: Data) {
        do {
            switch stage {
            case .serverInit:
                let serverInitMsg = try Ukey2.open(frame, expecting: .serverInit)
                guard let peerKey = serverInitMsg.bytes(4) else {
                    throw Ukey2.Refused(alert: .badPublicKey)
                }
                let established = try handshake.finish(
                    peerKeyMessage: peerKey,
                    clientInit: clientInit,
                    serverInit: frame,
                    asServer: false
                )
                channel = established
                pinCode = established.code

                sendRaw(clientFinish)
                sendRaw(OfflineFrame.connectionResponse(accepted: true).encoded)
                stage = .connectionResponse

            case .connectionResponse:
                guard case .connectionResponse(let accepted) = try OfflineFrame(frame) else { return }
                guard accepted else {
                    return finishWithRejection("Peer declined connection")
                }
                stage = .awaitingAnswer
                try sendSharing(.pairedKeyEncryption)
                try sendIntroductionIfNeeded()
                callbacks.onState(.awaitingAcceptance(deviceName: targetDeviceName, pinCode: pinCode))

            case .awaitingAnswer, .sendingFiles:
                guard var channel else { return fail("Missing Quick Share encryption channel") }
                let plain = try channel.open(frame)
                self.channel = channel
                try handleSecureOffline(OfflineFrame(plain))

            case .connecting, .closed:
                break
            }
        } catch {
            fail("Quick Share security handshake failed: \(error.localizedDescription)")
        }
    }

    private func handleSecureOffline(_ frame: OfflineFrame) throws {
        switch frame {
        case .payload(let piece) where piece.kind == .bytes:
            var buf = incomingMessages[piece.id] ?? Data()
            buf.append(piece.body)
            guard piece.isLast else {
                incomingMessages[piece.id] = buf
                return
            }
            incomingMessages[piece.id] = nil
            try handleSharingFrame(SharingFrame(buf))

        case .keepAlive(let ack):
            if !ack { try sendSecure(.keepAlive(ack: true)) }

        case .disconnection:
            if stage != .closed {
                finishWithRejection("Peer disconnected")
            }

        default:
            break
        }
    }

    private func handleSharingFrame(_ frame: SharingFrame) throws {
        switch frame {
        case .pairedKeyEncryption:
            try sendSharing(.pairedKeyResult)
            try sendIntroductionIfNeeded()

        case .pairedKeyResult:
            try sendIntroductionIfNeeded()

        case .response(let answer):
            switch answer {
            case .accept:
                stage = .sendingFiles
                try streamAllFiles()
            case .reject:
                finishWithRejection("Declined on \(targetDeviceName)")
            case .notEnoughSpace:
                finishWithRejection("Not enough storage space on \(targetDeviceName)")
            case .unsupported:
                finishWithRejection("File type unsupported on \(targetDeviceName)")
            case .timedOut:
                finishWithRejection("Confirmation timed out on \(targetDeviceName)")
            }

        case .cancel:
            finishWithRejection("Cancelled on \(targetDeviceName)")

        case .introduction, .other:
            break
        }
    }

    private func sendIntroductionIfNeeded() throws {
        guard !sentIntroduction else { return }
        sentIntroduction = true
        let offers = offeredPayloads.map { entry in
            SharingFrame.FileOffer(
                name: entry.url.lastPathComponent,
                payloadID: entry.id,
                size: entry.size,
                mimeType: Self.mimeType(for: entry.url)
            )
        }
        try sendSharing(.introduction(.init(files: offers)))
    }

    private func streamAllFiles() throws {
        let chunkSize = 256 * 1024
        var sentSoFar: Int64 = 0

        for item in offeredPayloads {
            let handle = try FileHandle(forReadingFrom: item.url)
            defer { try? handle.close() }

            var offset: Int64 = 0
            while true {
                let data = handle.readData(ofLength: chunkSize)
                if data.isEmpty { break }
                try sendSecure(.payload(.init(
                    id: item.id,
                    kind: .file,
                    totalSize: item.size,
                    offset: offset,
                    isLast: false,
                    body: data
                )))
                offset += Int64(data.count)
                sentSoFar += Int64(data.count)
                callbacks.onState(.transferring(
                    deviceName: targetDeviceName,
                    pinCode: pinCode,
                    bytesSent: sentSoFar,
                    totalBytes: totalBytes
                ))
            }

            // Final empty marker chunk matching Android Nearby Connections framing.
            try sendSecure(.payload(.init(
                id: item.id,
                kind: .file,
                totalSize: item.size,
                offset: offset,
                isLast: true,
                body: Data()
            )))
        }

        try? sendSecure(.disconnection)
        stage = .closed
        let count = offeredPayloads.count
        let conn = connection
        conn.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
            conn.cancel()
        })
        callbacks.onState(.completed(deviceName: targetDeviceName, fileCount: count))
    }

    private func sendSharing(_ frame: SharingFrame) throws {
        let data = frame.encoded
        let id = Int64.random(in: 1...Int64.max)
        try sendSecure(.payload(.init(
            id: id,
            kind: .bytes,
            totalSize: Int64(data.count),
            offset: 0,
            isLast: false,
            body: data
        )))
        try sendSecure(.payload(.init(
            id: id,
            kind: .bytes,
            totalSize: Int64(data.count),
            offset: Int64(data.count),
            isLast: true,
            body: Data()
        )))
    }

    private func sendSecure(_ frame: OfflineFrame) throws {
        guard var channel else {
            throw NSError(domain: "DroidLink.QuickShareSender", code: 2, userInfo: [NSLocalizedDescriptionKey: "Secure channel not established"])
        }
        let sealed = try channel.seal(frame.encoded)
        self.channel = channel
        sendRaw(sealed)
    }

    private func sendRaw(_ frame: Data) {
        guard stage != .closed else { return }
        var packet = Data([
            UInt8(truncatingIfNeeded: frame.count >> 24),
            UInt8(truncatingIfNeeded: frame.count >> 16),
            UInt8(truncatingIfNeeded: frame.count >> 8),
            UInt8(truncatingIfNeeded: frame.count)
        ])
        packet.append(frame)
        connection.send(content: packet, completion: .contentProcessed { [weak self] err in
            if let err {
                self?.fail("Quick Share send error: \(err.localizedDescription)")
            }
        })
    }

    private func finishWithRejection(_ reason: String) {
        guard stage != .closed else { return }
        stage = .closed
        connection.cancel()
        callbacks.onState(.rejected(deviceName: targetDeviceName, reason: reason))
    }

    private func fail(_ reason: String) {
        guard stage != .closed else { return }
        stage = .closed
        connection.cancel()
        callbacks.onState(.failed(reason))
    }

    private static func randomEndpointId() -> String {
        let chars = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        return String((0..<4).map { _ in chars.randomElement()! })
    }

    private static func mimeType(for url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "jpg", "jpeg": return "image/jpeg"
        case "png": return "image/png"
        case "heic": return "image/heic"
        case "mp4": return "video/mp4"
        case "pdf": return "application/pdf"
        case "apk": return "application/vnd.android.package-archive"
        case "txt": return "text/plain"
        default: return "application/octet-stream"
        }
    }
}

/// `[FEAT-2]` Outbound Google Quick Share Sender (Mac → Any Android Device on LAN).
/// Discovers `_FC9F5ED42C8A._tcp` mDNS services, performs UKEY2 handshake with 4-digit PIN
/// verification, and integrates with `DroidLinkShareExtension`.
@MainActor
public final class QuickShareSender: ObservableObject {
    public static let shareExtensionIdPrefix = "quickshare:"

    @Published public private(set) var nearbyDevices: [QuickShareNearbyDevice] = []
    @Published public private(set) var state: QuickShareOutboundState = .idle
    @Published public private(set) var activePinCode: String?
    @Published public private(set) var progressFraction: Double = 0.0

    public var onNearbyDevicesChanged: (([QuickShareNearbyDevice]) -> Void)?

    private let queue = DispatchQueue(label: "com.droidlink.macos.quickshare.sender", qos: .userInitiated)
    private var browser: NWBrowser?
    private var endpointsById: [String: NWEndpoint] = [:]
    private var activeSession: QuickShareOutboundSession?

    public init() {}

    public func startDiscovery() {
        guard browser == nil else { return }
        let params = NWParameters()
        params.includePeerToPeer = false
        let descriptor = NWBrowser.Descriptor.bonjourWithTXTRecord(
            type: QuickShareReceiver.serviceType,
            domain: nil
        )
        let nwBrowser = NWBrowser(for: descriptor, using: params)
        nwBrowser.browseResultsChangedHandler = { [weak self] results, _ in
            Task { @MainActor [weak self] in
                self?.ingestBrowseResults(results)
            }
        }
        nwBrowser.stateUpdateHandler = { [weak self] nwState in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if case .ready = nwState, case .idle = self.state {
                    self.state = .browsing
                }
            }
        }
        browser = nwBrowser
        nwBrowser.start(queue: queue)
    }

    public func stopDiscovery() {
        browser?.cancel()
        browser = nil
        if case .browsing = state {
            state = .idle
        }
    }

    /// Sends files to a discovered Nearby Quick Share Android device over UKEY2 + AES-256-CBC.
    public func sendFiles(_ urls: [URL], to device: QuickShareNearbyDevice) {
        let validURLs = urls.filter(\.isFileURL)
        guard !validURLs.isEmpty else {
            state = .failed("No valid local files selected")
            return
        }
        let endpoint: NWEndpoint
        if let resolved = endpointsById[device.id] {
            endpoint = resolved
        } else if let host = device.endpointHost, let port = device.endpointPort,
                  let nwPort = NWEndpoint.Port(rawValue: port) {
            endpoint = .hostPort(host: NWEndpoint.Host(host), port: nwPort)
        } else {
            state = .failed("Nearby Quick Share device \(device.displayName) is no longer reachable")
            return
        }
        sendFiles(validURLs, toEndpoint: endpoint, targetDeviceName: device.displayName)
    }

    /// Direct endpoint send helper (also used for deterministic loopback unit tests against `QuickShareReceiver`).
    public func sendFiles(
        _ urls: [URL],
        toHost host: String,
        port: UInt16,
        targetDeviceName: String = "Android Device"
    ) {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            state = .failed("Invalid Quick Share port")
            return
        }
        let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(host), port: nwPort)
        sendFiles(urls, toEndpoint: endpoint, targetDeviceName: targetDeviceName)
    }

    public func cancelActiveTransfer() {
        activeSession?.cancel()
        activeSession = nil
        activePinCode = nil
        progressFraction = 0.0
    }

    public func deviceForShareExtensionId(_ shareExtensionTargetId: String) -> QuickShareNearbyDevice? {
        guard shareExtensionTargetId.hasPrefix(Self.shareExtensionIdPrefix) else { return nil }
        let rawId = String(shareExtensionTargetId.dropFirst(Self.shareExtensionIdPrefix.count))
        return nearbyDevices.first { $0.id == rawId }
    }

    private func sendFiles(_ urls: [URL], toEndpoint endpoint: NWEndpoint, targetDeviceName: String) {
        activeSession?.cancel()
        activePinCode = nil
        progressFraction = 0.0

        let params = NWParameters.tcp
        params.includePeerToPeer = false
        let conn = NWConnection(to: endpoint, using: params)
        let session = QuickShareOutboundSession(
            connection: conn,
            queue: queue,
            senderName: QuickShareReceiver.macName(),
            targetDeviceName: targetDeviceName,
            files: urls,
            callbacks: .init(onState: { [weak self] newState in
                Task { @MainActor [weak self] in
                    self?.applySessionState(newState)
                }
            })
        )
        activeSession = session
        session.start()
    }

    private func applySessionState(_ newState: QuickShareOutboundState) {
        state = newState
        activePinCode = newState.pinCode
        switch newState {
        case .transferring(_, _, let sent, let total):
            progressFraction = total > 0 ? min(1.0, max(0.0, Double(sent) / Double(total))) : 0.0
        case .completed:
            progressFraction = 1.0
            activeSession = nil
        case .rejected, .failed:
            progressFraction = 0.0
            activeSession = nil
        default:
            break
        }
    }

    private func ingestBrowseResults(_ results: Set<NWBrowser.Result>) {
        var discovered: [QuickShareNearbyDevice] = []
        var newEndpoints: [String: NWEndpoint] = [:]

        for result in results {
            guard case .service(let name, _, _, _) = result.endpoint else { continue }
            var displayName = name
            var kindRaw = 1

            if case .bonjour(let txt) = result.metadata,
               let encodedN = txt["n"],
               let parsed = QuickShareNearbyDevice.parseEndpointInfoBase64(encodedN) {
                displayName = parsed.name
                kindRaw = parsed.kindRaw
            }

            // Exclude this Mac's own Quick Share advertisement if local receiver is running.
            if displayName == QuickShareReceiver.macName(), kindRaw == EndpointInfo.Kind.computer.rawValue {
                continue
            }

            let id = name
            newEndpoints[id] = result.endpoint
            discovered.append(QuickShareNearbyDevice(
                id: id,
                serviceName: name,
                displayName: displayName,
                deviceKindRaw: kindRaw
            ))
        }

        endpointsById = newEndpoints
        nearbyDevices = discovered.sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
        onNearbyDevicesChanged?(nearbyDevices)
    }
}
