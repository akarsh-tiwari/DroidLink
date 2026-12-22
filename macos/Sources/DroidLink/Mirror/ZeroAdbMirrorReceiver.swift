import AppKit
import CoreMedia
import CoreVideo
import DroidLinkCore
import Foundation
import Network
import Security
import VideoToolbox

/// Zero-ADB Hardware-Accelerated Screen Mirror Receiver on macOS.
/// Listens on port 47925 over mutual-TLS 1.3, validates peer X.509 certificate pinning via Keychain,
/// hardware-decodes incoming H.264 Annex-B frames via VideoToolbox (`VTDecompressionSession`),
/// and relays mouse/touch/scroll/keyboard/navigation commands back to Android AccessibilityService.
@MainActor
public final class ZeroAdbMirrorReceiver: ObservableObject, DroidLinkFeatureModule {
    public static let frameMagicDLM3: UInt32 = 0x444C4D33 // "DLM3"

    @Published public private(set) var isListening: Bool = false
    @Published public private(set) var isStreaming: Bool = false
    @Published public private(set) var latestFrame: CGImage?
    @Published public private(set) var frameWidth: Int = 0
    @Published public private(set) var frameHeight: Int = 0
    @Published public private(set) var rotationDegrees: Int = 0
    @Published public private(set) var fps: Double = 0
    @Published public private(set) var accessibilityReady: Bool = false
    @Published public private(set) var statusMessage: String = "Ready — Zero-ADB mTLS 1.3"
    @Published public private(set) var peerDeviceId: String?

    public let handledTypes: Set<MessageType> = [.mirrorStatus, .mirrorStop]

    private weak var router: DroidLinkTransportRouter?
    private let keychain: DroidLinkKeychain
    private let networkQueue = DispatchQueue(label: "com.droidlink.mirror.mtls", qos: .userInteractive)
    private var listener: NWListener?
    private var activeConnection: NWConnection?
    private let decoder = MirrorH264HardwareDecoder()
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    private var frameCounter = 0
    private var fpsWindowStart = Date()

    public init(router: DroidLinkTransportRouter? = nil, keychain: DroidLinkKeychain = .shared) {
        self.router = router
        self.keychain = keychain
    }

    public func attach(router: DroidLinkTransportRouter) {
        self.router = router
    }

    public func startMirrorSession(deviceId: String? = nil, maxWidth: Int = 1080, maxHeight: Int = 2400, fps: Int = 60, bitrateBps: Int = 8_000_000) {
        self.peerDeviceId = deviceId
        startServerIfNeeded()
        statusMessage = "Waiting for Android screen capture approval…"
        Task {
            try? await router?.send(
                type: .mirrorStart,
                payload: MirrorStartPayload(
                    streamPort: Int(DroidLinkPorts.mirrorStreamPort),
                    maxWidth: maxWidth,
                    maxHeight: maxHeight,
                    fps: fps,
                    bitrateBps: bitrateBps,
                    includeAudio: false
                ),
                toDeviceId: deviceId
            )
        }
    }

    public func stopMirrorSession(notifyPeer: Bool = true) {
        let target = peerDeviceId
        activeConnection?.cancel()
        activeConnection = nil
        isStreaming = false
        fps = 0
        statusMessage = "Stopped"
        decoder.reset()
        if notifyPeer {
            Task {
                try? await router?.send(
                    type: .mirrorStop,
                    payload: MirrorStopPayload(reason: "Stopped on Mac"),
                    toDeviceId: target
                )
            }
        }
    }

    public func requestKeyFrame() {
        let target = peerDeviceId
        Task {
            try? await router?.send(
                type: .mirrorConfig,
                payload: MirrorConfigPayload(requestKeyFrame: true),
                toDeviceId: target
            )
        }
    }

    public func sendInput(_ input: MirrorInputPayload) {
        let target = peerDeviceId
        Task {
            try? await router?.send(
                type: .mirrorInput,
                payload: input,
                toDeviceId: target
            )
        }
    }

    public func startServerIfNeeded() {
        guard listener == nil else { return }
        guard let identityInfo = try? keychain.ensureIdentity(),
              let secIdentity = sec_identity_create(identityInfo.secIdentity),
              let nwPort = NWEndpoint.Port(rawValue: DroidLinkPorts.mirrorStreamPort) else {
            statusMessage = "Failed to initialize mTLS 1.3 identity for mirroring"
            return
        }

        let tls = DroidLinkSessionManager.makeTLSParameters(secIdentity: secIdentity, peerCertBox: nil, isServer: true)
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let params = NWParameters(tls: tls, tcp: tcp)
        params.allowLocalEndpointReuse = true

        guard let nwListener = try? NWListener(using: params, on: nwPort) else {
            statusMessage = "Port \(DroidLinkPorts.mirrorStreamPort) unavailable"
            return
        }

        nwListener.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                switch state {
                case .ready:
                    self?.isListening = true
                case .failed(let err):
                    self?.isListening = false
                    self?.statusMessage = "Mirror listener failed: \(err.localizedDescription)"
                default:
                    break
                }
            }
        }

        nwListener.newConnectionHandler = { [weak self] conn in
            Task { @MainActor in
                self?.acceptEncryptedMirrorConnection(conn)
            }
        }

        nwListener.start(queue: networkQueue)
        listener = nwListener
    }

    public func stopServer() {
        stopMirrorSession(notifyPeer: false)
        listener?.cancel()
        listener = nil
        isListening = false
    }

    public func handle(envelope: RawWireEnvelope) async {
        switch envelope.type {
        case .mirrorStatus:
            guard let st = try? envelope.decodePayload(MirrorStatusPayload.self) else { return }
            peerDeviceId = envelope.deviceId
            accessibilityReady = st.accessibilityReady
            if st.width > 0 { frameWidth = st.width }
            if st.height > 0 { frameHeight = st.height }
            rotationDegrees = st.rotationDegrees
            if let msg = st.message, !msg.isEmpty {
                statusMessage = msg
            } else if st.active {
                statusMessage = "Live · mTLS 1.3"
            }
        case .mirrorStop:
            stopMirrorSession(notifyPeer: false)
        default:
            break
        }
    }

    // MARK: - Encrypted Frame Receiver

    private func acceptEncryptedMirrorConnection(_ conn: NWConnection) {
        activeConnection?.cancel()
        activeConnection = conn
        decoder.reset()

        conn.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                // Enforce pinned peer certificate check against Keychain trusted devices
                if let secMeta = conn.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata {
                    var trustedPeer = false
                    sec_protocol_metadata_access_peer_certificate_chain(secMeta.securityProtocolMetadata) { cert in
                        if !trustedPeer {
                            let secCert = sec_certificate_copy_ref(cert).takeRetainedValue()
                            let der = SecCertificateCopyData(secCert) as Data
                            let fp = DroidLinkCrypto.sha256Hex(der, uppercase: true)
                            if self.keychain.isTrusted(fingerprint: fp) != nil {
                                trustedPeer = true
                            }
                        }
                    }
                    if !trustedPeer {
                        conn.cancel()
                        Task { @MainActor in
                            self.statusMessage = "Rejected untrusted mirror peer certificate"
                        }
                        return
                    }
                }
                Task { @MainActor in
                    self.isStreaming = true
                    self.statusMessage = "Live · mTLS 1.3 Hardware Decode"
                }
                self.readNextFrameHeader(from: conn)
            case .failed, .cancelled:
                Task { @MainActor in
                    if self.activeConnection === conn {
                        self.isStreaming = false
                        self.fps = 0
                    }
                }
            default:
                break
            }
        }
        conn.start(queue: networkQueue)
    }

    private nonisolated func readNextFrameHeader(from conn: NWConnection) {
        conn.receive(minimumIncompleteLength: 24, maximumLength: 24) { [weak self] data, _, isComplete, error in
            guard let self, error == nil, let hdr = data, hdr.count == 24 else {
                conn.cancel()
                return
            }

            let magic = hdr.subdata(in: 0..<4).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).bigEndian }
            guard magic == Self.frameMagicDLM3 else {
                conn.cancel()
                return
            }

            let width = Int(hdr.subdata(in: 4..<6).withUnsafeBytes { $0.loadUnaligned(as: UInt16.self).bigEndian })
            let height = Int(hdr.subdata(in: 6..<8).withUnsafeBytes { $0.loadUnaligned(as: UInt16.self).bigEndian })
            let rotDeg = Int(hdr[8] & 0x03) * 90
            let ptsUs = hdr.subdata(in: 12..<20).withUnsafeBytes { $0.loadUnaligned(as: Int64.self).bigEndian }
            let payloadLen = Int(hdr.subdata(in: 20..<24).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).bigEndian })

            guard payloadLen > 0, payloadLen <= 8 * 1024 * 1024 else {
                conn.cancel()
                return
            }

            self.readExactPayload(from: conn, remaining: payloadLen, acc: Data(capacity: payloadLen)) { payload in
                guard let payload else {
                    conn.cancel()
                    return
                }
                self.decoder.decodeAnnexB(payload, ptsUs: ptsUs) { [weak self] pixelBuffer in
                    guard let self else { return }
                    let ci = CIImage(cvPixelBuffer: pixelBuffer)
                    let rect = CGRect(x: 0, y: 0, width: CVPixelBufferGetWidth(pixelBuffer), height: CVPixelBufferGetHeight(pixelBuffer))
                    guard let cg = self.ciContext.createCGImage(ci, from: rect) else { return }
                    Task { @MainActor in
                        self.latestFrame = cg
                        if width > 0 { self.frameWidth = width }
                        if height > 0 { self.frameHeight = height }
                        self.rotationDegrees = rotDeg
                        self.isStreaming = true
                        self.frameCounter += 1
                        let now = Date()
                        let dt = now.timeIntervalSince(self.fpsWindowStart)
                        if dt >= 1.0 {
                            self.fps = Double(self.frameCounter) / dt
                            self.frameCounter = 0
                            self.fpsWindowStart = now
                        }
                    }
                }
                if !isComplete {
                    self.readNextFrameHeader(from: conn)
                }
            }
        }
    }

    private nonisolated func readExactPayload(
        from conn: NWConnection,
        remaining: Int,
        acc: Data,
        completion: @escaping (Data?) -> Void
    ) {
        if remaining == 0 {
            completion(acc)
            return
        }
        conn.receive(minimumIncompleteLength: 1, maximumLength: remaining) { [weak self] data, _, isComplete, error in
            guard let self, error == nil, let chunk = data, !chunk.isEmpty else {
                completion(nil)
                return
            }
            var next = acc
            next.append(chunk)
            let left = remaining - chunk.count
            if left == 0 {
                completion(next)
            } else if isComplete {
                completion(nil)
            } else {
                self.readExactPayload(from: conn, remaining: left, acc: next, completion: completion)
            }
        }
    }
}

/// Hardware H.264 Annex-B decoder powered by Apple VideoToolbox (`VTDecompressionSession`).
private final class MirrorH264HardwareDecoder: @unchecked Sendable {
    private let lock = NSLock()
    private var sps: Data?
    private var pps: Data?
    private var formatDesc: CMVideoFormatDescription?
    private var session: VTDecompressionSession?

    func reset() {
        lock.lock()
        defer { lock.unlock() }
        if let s = session {
            VTDecompressionSessionInvalidate(s)
        }
        session = nil
        formatDesc = nil
        sps = nil
        pps = nil
    }

    func decodeAnnexB(_ data: Data, ptsUs: Int64, onPixelBuffer: @escaping (CVPixelBuffer) -> Void) {
        let nalUnits = splitAnnexBNALUs(data)
        for nalu in nalUnits {
            guard let firstByte = nalu.first else { continue }
            let nalType = firstByte & 0x1F
            switch nalType {
            case 7:
                lock.lock()
                sps = nalu
                rebuildSessionLocked()
                lock.unlock()
            case 8:
                lock.lock()
                pps = nalu
                rebuildSessionLocked()
                lock.unlock()
            case 1, 5:
                decodeVideoNALU(nalu, ptsUs: ptsUs, onPixelBuffer: onPixelBuffer)
            default:
                break
            }
        }
    }

    private func rebuildSessionLocked() {
        guard let sps, let pps else { return }
        var newDesc: CMVideoFormatDescription?
        let status: OSStatus = sps.withUnsafeBytes { spsRaw in
            pps.withUnsafeBytes { ppsRaw in
                guard let spsPtr = spsRaw.bindMemory(to: UInt8.self).baseAddress,
                      let ppsPtr = ppsRaw.bindMemory(to: UInt8.self).baseAddress else { return -1 }
                let pointers: [UnsafePointer<UInt8>] = [spsPtr, ppsPtr]
                let sizes: [Int] = [sps.count, pps.count]
                return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: kCFAllocatorDefault,
                    parameterSetCount: 2,
                    parameterSetPointers: pointers,
                    parameterSetSizes: sizes,
                    nalUnitHeaderLength: 4,
                    formatDescriptionOut: &newDesc
                )
            }
        }
        guard status == noErr, let desc = newDesc else { return }
        formatDesc = desc
        if let old = session {
            VTDecompressionSessionInvalidate(old)
            session = nil
        }
        let attrs: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferMetalCompatibilityKey: true
        ]
        var newSession: VTDecompressionSession?
        VTDecompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            formatDescription: desc,
            decoderSpecification: nil,
            imageBufferAttributes: attrs as CFDictionary,
            outputCallback: nil,
            decompressionSessionOut: &newSession
        )
        session = newSession
    }

    private func decodeVideoNALU(_ nalu: Data, ptsUs: Int64, onPixelBuffer: @escaping (CVPixelBuffer) -> Void) {
        lock.lock()
        let curSession = session
        let curDesc = formatDesc
        lock.unlock()
        guard let curSession, let curDesc else { return }

        var avcc = Data(capacity: 4 + nalu.count)
        var lenBE = UInt32(nalu.count).bigEndian
        withUnsafeBytes(of: &lenBE) { avcc.append(contentsOf: $0) }
        avcc.append(nalu)

        var blockBuffer: CMBlockBuffer?
        let status = avcc.withUnsafeMutableBytes { raw -> OSStatus in
            guard let base = raw.baseAddress else { return -1 }
            var buf: CMBlockBuffer?
            let s1 = CMBlockBufferCreateWithMemoryBlock(
                allocator: kCFAllocatorDefault,
                memoryBlock: nil,
                blockLength: avcc.count,
                blockAllocator: kCFAllocatorDefault,
                customBlockSource: nil,
                offsetToData: 0,
                dataLength: avcc.count,
                flags: 0,
                blockBufferOut: &buf
            )
            guard s1 == kCMBlockBufferNoErr, let b = buf else { return s1 }
            let s2 = CMBlockBufferReplaceDataBytes(
                with: base,
                blockBuffer: b,
                offsetIntoDestination: 0,
                dataLength: avcc.count
            )
            blockBuffer = b
            return s2
        }
        guard status == kCMBlockBufferNoErr, let blockBuffer else { return }

        var sampleBuffer: CMSampleBuffer?
        var sampleSize = avcc.count
        var timing = CMSampleTimingInfo(
            duration: .invalid,
            presentationTimeStamp: CMTime(value: ptsUs, timescale: 1_000_000),
            decodeTimeStamp: .invalid
        )
        let sbStatus = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: blockBuffer,
            formatDescription: curDesc,
            sampleCount: 1,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &sampleSize,
            sampleBufferOut: &sampleBuffer
        )
        guard sbStatus == noErr, let sampleBuffer else { return }

        let decodeFlags: VTDecodeFrameFlags = [._EnableAsynchronousDecompression]
        VTDecompressionSessionDecodeFrame(
            curSession,
            sampleBuffer: sampleBuffer,
            flags: decodeFlags,
            infoFlagsOut: nil
        ) { status, _, imageBuffer, _, _ in
            if status == noErr, let pb = imageBuffer {
                onPixelBuffer(pb)
            }
        }
    }

    private func splitAnnexBNALUs(_ data: Data) -> [Data] {
        let bytes = [UInt8](data)
        var starts: [(offset: Int, codeLen: Int)] = []
        var i = 0
        while i + 3 < bytes.count {
            if bytes[i] == 0 && bytes[i + 1] == 0 {
                if bytes[i + 2] == 1 {
                    starts.append((i, 3))
                    i += 3
                    continue
                } else if i + 3 < bytes.count && bytes[i + 2] == 0 && bytes[i + 3] == 1 {
                    starts.append((i, 4))
                    i += 4
                    continue
                }
            }
            i += 1
        }
        guard !starts.isEmpty else { return [data] }
        var result: [Data] = []
        for idx in 0..<starts.count {
            let start = starts[idx].offset + starts[idx].codeLen
            let end = (idx + 1 < starts.count) ? starts[idx + 1].offset : bytes.count
            if end > start {
                result.append(Data(bytes[start..<end]))
            }
        }
        return result
    }
}
