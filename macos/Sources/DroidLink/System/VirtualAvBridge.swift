import Foundation
import AppKit
import SwiftUI
import Network
import VideoToolbox
import CoreMedia
import CoreVideo
import CoreImage
import AVFoundation
import DroidLinkCore
import Security

public enum WebcamResolutionPreset: String, CaseIterable, Identifiable, Sendable {
    case hd720p = "720p"
    case fhd1080p = "1080p"
    case fhd1080p60 = "1080p60"

    public var id: String { rawValue }
    public var width: Int { self == .hd720p ? 1280 : 1920 }
    public var height: Int { self == .hd720p ? 720 : 1080 }
    public var defaultFps: Int { self == .fhd1080p60 ? 60 : 30 }
    public var defaultBitrateKbps: Int {
        switch self {
        case .hd720p: return 3500
        case .fhd1080p: return 6500
        case .fhd1080p60: return 9500
        }
    }
}

/// Low-latency LAN Webcam & Mic receiver for macOS.
/// - Signals Android via `av_stream_start` / `av_stream_offer` / `av_stream_stop` / `av_stream_config`.
/// - Supports both V2 framing (`[0xD2][kind:1][flags:1][orientationDeg:2 BE][ptsUs:8 BE][len:4 BE][payload]`)
///   and V1 framing (`[kind:1][ptsUs:8 BE][len:4 BE][payload]`).
/// - Hardware-decodes H.264 Annex-B NALUs via Apple Silicon `VTDecompressionSession` or accepts raw NV12 frames
///   and publishes them directly into `CameraExtensionManager` (CoreMediaIO System Extension) + live SwiftUI preview.
/// - Routes 48kHz 16-bit PCM audio into `AVAudioEngine`.
@MainActor
public final class VirtualAvBridge: ObservableObject, DroidLinkFeatureModule {
    @Published public private(set) var isConnecting: Bool = false
    @Published public private(set) var isStreaming: Bool = false {
        didSet {
            if oldValue != isStreaming {
                onStreamingStateChanged?(isStreaming)
                webcamLiveControl?.setWebcamActive(isStreaming, sessionId: activeSessionId)
            }
        }
    }
    @Published public private(set) var activeSessionId: String?
    @Published public private(set) var previewImage: NSImage?
    @Published public private(set) var receivedFps: Int = 0
    @Published public private(set) var orientationDegrees: Int = 0
    @Published public var cameraFacing: String = "back"
    @Published public var resolutionPreset: WebcamResolutionPreset = .hd720p
    @Published public var torchEnabled: Bool = false
    @Published public var zoomRatio: Double = 1.0
    @Published public var exposureCompensation: Int = 0
    @Published public var orientationLocked: Bool = false
    @Published public var targetFps: Int = 30
    @Published public var micMuted: Bool = false
    @Published public var monitorMicLocally: Bool = false
    @Published public private(set) var isAudioStreaming: Bool = false
    @Published public private(set) var isEncryptedTls: Bool = true
    @Published public private(set) var lastError: String?
    @Published public private(set) var lastOfferLocalHost: String?

    public let cameraExtensionManager: CameraExtensionManager
    public let virtualMicDriverManager: VirtualMicDriverManager
    public let sharedMicRing: SharedMicRingBuffer

    public let handledTypes: Set<MessageType> = [
        .avStreamStart,
        .avStreamStop,
        .avStreamAnswer,
        .avStreamConfig,
        .avStreamTelemetry,
        .avStreamIce
    ]

    /// Hook for external CoreMediaIO / preview consumers.
    public nonisolated(unsafe) var onDecodedVideoFrame: ((CVPixelBuffer, CMTime) -> Void)?
    /// `[FEAT-20]` Notifies Smart Bandwidth QoS and live webcam controls when streaming starts or stops.
    public var onStreamingStateChanged: ((Bool) -> Void)?
    /// Resolves the best local host IP to advertise in the SDP offer (e.g. USB loopback or active peer LAN subnet).
    public var localHostForPeerProvider: (@MainActor () -> String?)?
    public weak var webcamLiveControl: WebcamLiveControlClient?

    nonisolated public static let mediaStreamPort: UInt16 = 47924
    nonisolated public static let v2MagicByte: UInt8 = 0xD2

    private weak var router: DroidLinkTransportRouter?
    private let keychain: DroidLinkKeychain
    private var mediaListener: NWListener?
    private var activeMediaConnection: NWConnection?
    private let mediaQueue = DispatchQueue(label: "com.droidlink.macos.avbridge", qos: .userInteractive)
    private let decoder = H264HardwareDecoder()
    private let audioRouter = PcmVirtualAudioPlayer()
    private nonisolated(unsafe) let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private var frameCounter = 0
    private var lastFpsTick = Date()
    private nonisolated(unsafe) var latestOrientationDeg: Int = 0
    private nonisolated(unsafe) var monitorLocallyFlag: Bool = false

    public init(
        router: DroidLinkTransportRouter? = nil,
        keychain: DroidLinkKeychain = .shared,
        cameraExtensionManager: CameraExtensionManager? = nil,
        virtualMicDriverManager: VirtualMicDriverManager? = nil,
        sharedMicRing: SharedMicRingBuffer? = nil
    ) {
        self.router = router
        self.keychain = keychain
        self.cameraExtensionManager = cameraExtensionManager ?? CameraExtensionManager()
        self.virtualMicDriverManager = virtualMicDriverManager ?? VirtualMicDriverManager()
        self.sharedMicRing = sharedMicRing ?? SharedMicRingBuffer()
        decoder.onPixelBuffer = { [weak self] pixelBuffer, ptsUs in
            guard let self else { return }
            let cmTime = CMTime(value: ptsUs, timescale: 1_000_000)
            self.cameraExtensionManager.publishFrame(
                pixelBuffer: pixelBuffer,
                orientationDegrees: self.latestOrientationDeg,
                ptsNanoseconds: ptsUs * 1_000
            )
            self.onDecodedVideoFrame?(pixelBuffer, cmTime)
            self.updatePreview(from: pixelBuffer)
        }
    }

    public func attach(router: DroidLinkTransportRouter) {
        self.router = router
        self.virtualMicDriverManager.attach(router: router)
    }

    public func startVirtualMicOnly(deviceId: String) {
        startStream(deviceId: deviceId, video: false, audio: true)
    }

    public func startStream(
        deviceId: String,
        video: Bool = true,
        audio: Bool = true,
        preset: WebcamResolutionPreset? = nil,
        fps: Int = 30
    ) {
        let effectivePreset = preset ?? resolutionPreset
        resolutionPreset = effectivePreset

        let sessionId = UUID().uuidString
        activeSessionId = sessionId
        isConnecting = true
        isStreaming = false
        lastError = nil

        startMediaListener()
        if audio {
            sharedMicRing.openOrCreate()
            sharedMicRing.setStreaming(true)
            isAudioStreaming = true
            monitorLocallyFlag = monitorMicLocally
            if monitorMicLocally {
                audioRouter.start()
            }
            virtualMicDriverManager.broadcastStatus(isStreamingAudio: true, toDeviceId: deviceId)
        }

        let providedHost = localHostForPeerProvider?()?.trimmingCharacters(in: .whitespacesAndNewlines)
        let localIp = (providedHost?.isEmpty == false)
            ? providedHost!
            : (QRPairingController.discoverLocalIPv4Addresses().first ?? "127.0.0.1")
        lastOfferLocalHost = localIp
        let sdpDescriptor = "v=0\no=droidlink-mac 0 0 IN IP4 \(localIp)\nc=IN IP4 \(localIp)\nm=video \(Self.mediaStreamPort) TCP H264\na=audio:pcm16-48000-1\n"

        Task {
            do {
                try await router?.send(
                    type: .avStreamStart,
                    payload: AvStreamStartPayload(
                        sessionId: sessionId,
                        video: video,
                        audio: audio,
                        cameraFacing: cameraFacing,
                        width: effectivePreset.width,
                        height: effectivePreset.height,
                        fps: fps,
                        bitrateKbps: effectivePreset.defaultBitrateKbps,
                        pixelFormat: "h264",
                        orientationDegrees: orientationDegrees,
                        framingVersion: 2
                    ),
                    toDeviceId: deviceId
                )
                try await router?.send(
                    type: .avStreamOffer,
                    payload: AvStreamSdpPayload(sessionId: sessionId, sdp: sdpDescriptor),
                    toDeviceId: deviceId
                )
            } catch {
                self.isConnecting = false
                self.isStreaming = false
                self.lastError = "Failed to signal webcam stream: \(error.localizedDescription)"
            }
        }
    }

    public func stopStream(deviceId: String? = nil) {
        let sid = activeSessionId
        activeSessionId = nil
        isConnecting = false
        isStreaming = false
        activeMediaConnection?.cancel()
        activeMediaConnection = nil
        mediaListener?.cancel()
        mediaListener = nil
        sharedMicRing.setStreaming(false)
        isAudioStreaming = false
        audioRouter.stop()
        decoder.reset()
        cameraExtensionManager.markStreamStopped()
        previewImage = nil
        receivedFps = 0
        virtualMicDriverManager.broadcastStatus(isStreamingAudio: false, toDeviceId: deviceId)

        if let sid {
            Task {
                try? await router?.send(
                    type: .avStreamStop,
                    payload: AvStreamStopPayload(sessionId: sid, reason: "Stopped by Mac"),
                    toDeviceId: deviceId
                )
            }
        }
    }

    public func updateStreamConfig(deviceId: String, focusPoint: CGPoint? = nil) {
        guard let sid = activeSessionId else { return }
        let clampedZoom = max(1.0, min(8.0, zoomRatio))
        let clampedExp = max(-12, min(12, exposureCompensation))
        let effectiveFps = max(15, min(60, targetFps))
        Task {
            try? await router?.send(
                type: .avStreamConfig,
                payload: AvStreamConfigPayload(
                    sessionId: sid,
                    cameraFacing: cameraFacing,
                    torchEnabled: torchEnabled,
                    zoomRatio: clampedZoom,
                    micMuted: micMuted,
                    resolutionPreset: resolutionPreset.rawValue,
                    orientationDegrees: orientationDegrees,
                    fps: effectiveFps,
                    exposureCompensation: clampedExp,
                    focusNormX: focusPoint.map { max(0.0, min(1.0, Double($0.x))) },
                    focusNormY: focusPoint.map { max(0.0, min(1.0, Double($0.y))) },
                    orientationLocked: orientationLocked
                ),
                toDeviceId: deviceId
            )
        }
    }

    public func handle(envelope: RawWireEnvelope) async {
        switch envelope.type {
        case .avStreamStart:
            if let cfg = try? envelope.decodePayload(AvStreamStartPayload.self) {
                activeSessionId = cfg.sessionId
                cameraFacing = cfg.cameraFacing
                resolutionPreset = (cfg.width >= 1920 || cfg.height >= 1080) ? .fhd1080p : .hd720p
                orientationDegrees = cfg.orientationDegrees
                latestOrientationDeg = cfg.orientationDegrees
                isStreaming = true
                startMediaListener()
                if cfg.audio {
                    sharedMicRing.openOrCreate()
                    sharedMicRing.setStreaming(true)
                    isAudioStreaming = true
                    monitorLocallyFlag = monitorMicLocally
                    if monitorMicLocally { audioRouter.start() }
                    virtualMicDriverManager.broadcastStatus(isStreamingAudio: true, toDeviceId: envelope.deviceId)
                }
            }
        case .avStreamConfig:
            if let cfg = try? envelope.decodePayload(AvStreamConfigPayload.self) {
                if let deg = cfg.orientationDegrees {
                    orientationDegrees = deg
                    latestOrientationDeg = deg
                }
                if let facing = cfg.cameraFacing { cameraFacing = facing }
                if let res = cfg.resolutionPreset, let p = WebcamResolutionPreset(rawValue: res) {
                    resolutionPreset = p
                }
            }
        case .avStreamTelemetry:
            if let tel = try? envelope.decodePayload(AvStreamTelemetryPayload.self) {
                orientationDegrees = tel.orientationDegrees
                latestOrientationDeg = tel.orientationDegrees
            }
        case .avStreamStop:
            stopStream(deviceId: nil)
        default:
            break
        }
    }

    // MARK: - Encrypted Mutual-TLS 1.3 Media Stream Socket Receiver (V2 + V1 framing)

    private func startMediaListener() {
        mediaListener?.cancel()
        guard let port = NWEndpoint.Port(rawValue: Self.mediaStreamPort) else { return }
        do {
            let identityInfo = try keychain.ensureIdentity()
            guard let secIdentity = sec_identity_create(identityInfo.secIdentity) else {
                lastError = "Unable to initialize mTLS 1.3 identity for webcam receiver"
                return
            }
            let tls = DroidLinkSessionManager.makeTLSParameters(
                secIdentity: secIdentity,
                peerCertBox: nil,
                isServer: true
            )
            let tcp = NWProtocolTCP.Options()
            tcp.noDelay = true
            let params = NWParameters(tls: tls, tcp: tcp)
            params.allowLocalEndpointReuse = true
            let listener = try NWListener(using: params, on: port)
            listener.newConnectionHandler = { [weak self] conn in
                Task { @MainActor [weak self] in
                    self?.attachMediaConnection(conn)
                }
            }
            listener.start(queue: mediaQueue)
            mediaListener = listener
            isEncryptedTls = true
            lastError = nil
        } catch {
            lastError = "Failed to bind mTLS media port \(Self.mediaStreamPort): \(error.localizedDescription)"
            NSLog("[DroidLink][AV] Failed to bind mTLS media port \(Self.mediaStreamPort): \(error.localizedDescription)")
        }
    }

    private func attachMediaConnection(_ connection: NWConnection) {
        activeMediaConnection?.cancel()
        activeMediaConnection = connection
        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                // Verify peer certificate SHA-256 against Keychain trusted devices before reading media frames
                if let secMeta = connection.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata {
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
                        connection.cancel()
                        Task { @MainActor in
                            self.isConnecting = false
                            self.isStreaming = false
                            self.lastError = "Rejected untrusted peer on webcam port \(Self.mediaStreamPort)"
                        }
                        return
                    }
                } else {
                    connection.cancel()
                    Task { @MainActor in
                        self.isConnecting = false
                        self.isStreaming = false
                    }
                    return
                }
                Task { @MainActor in
                    self.isConnecting = false
                    self.isStreaming = true
                    self.lastError = nil
                }
                self.readPacketMagic(on: connection)
            case .failed(let err):
                Task { @MainActor in
                    self.isConnecting = false
                    if self.activeMediaConnection === connection {
                        self.isStreaming = false
                    }
                    self.lastError = "Encrypted webcam stream closed: \(err.localizedDescription)"
                }
                connection.cancel()
            case .cancelled:
                Task { @MainActor in
                    self.isConnecting = false
                    if self.activeMediaConnection === connection {
                        self.isStreaming = false
                    }
                }
            default:
                break
            }
        }
        connection.start(queue: mediaQueue)
    }

    private nonisolated func readPacketMagic(on connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1) { [weak self] data, _, isComplete, error in
            guard let self, let first = data?.first, error == nil else {
                if isComplete || error != nil { connection.cancel() }
                return
            }
            if first == Self.v2MagicByte {
                // Remaining 16 bytes of v2 header: [kind:1][flags:1][orientationDeg:2 BE][ptsUs:8 BE][len:4 BE]
                connection.receive(minimumIncompleteLength: 16, maximumLength: 16) { [weak self] hdr, _, _, err in
                    guard let self, let hdr, hdr.count == 16, err == nil else {
                        connection.cancel()
                        return
                    }
                    let kind = hdr[0]
                    let orientationDeg = Int(hdr.subdata(in: 2..<4).withUnsafeBytes { $0.loadUnaligned(as: UInt16.self).bigEndian })
                    let ptsUs = hdr.subdata(in: 4..<12).withUnsafeBytes { $0.loadUnaligned(as: Int64.self).bigEndian }
                    let payloadLen = Int(hdr.subdata(in: 12..<16).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).bigEndian })
                    guard payloadLen > 0, payloadLen <= 8 * 1024 * 1024 else {
                        connection.cancel()
                        return
                    }
                    self.latestOrientationDeg = orientationDeg
                    self.readPacketPayload(on: connection, kind: kind, orientationDeg: orientationDeg, ptsUs: ptsUs, length: payloadLen)
                }
            } else {
                // Remaining 12 bytes of v1 header: [ptsUs:8 BE][len:4 BE]
                connection.receive(minimumIncompleteLength: 12, maximumLength: 12) { [weak self] hdr, _, _, err in
                    guard let self, let hdr, hdr.count == 12, err == nil else {
                        connection.cancel()
                        return
                    }
                    let ptsUs = hdr.subdata(in: 0..<8).withUnsafeBytes { $0.loadUnaligned(as: Int64.self).bigEndian }
                    let payloadLen = Int(hdr.subdata(in: 8..<12).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).bigEndian })
                    guard payloadLen > 0, payloadLen <= 8 * 1024 * 1024 else {
                        connection.cancel()
                        return
                    }
                    self.readPacketPayload(on: connection, kind: first, orientationDeg: 0, ptsUs: ptsUs, length: payloadLen)
                }
            }
        }
    }

    private nonisolated func readPacketPayload(
        on connection: NWConnection,
        kind: UInt8,
        orientationDeg: Int,
        ptsUs: Int64,
        length: Int
    ) {
        connection.receive(minimumIncompleteLength: length, maximumLength: length) { [weak self] data, _, _, error in
            guard let self, let payload = data, payload.count == length, error == nil else {
                connection.cancel()
                return
            }

            if kind == 1 {
                self.decoder.decodeAnnexBFrame(payload, ptsUs: ptsUs)
            } else if kind == 2 {
                // Feed directly into native CoreAudio HAL DroidLink Virtual Mic shared ring buffer (zero BlackHole)
                self.sharedMicRing.writePcm16(payload, inputChannels: 1)
                if self.monitorLocallyFlag {
                    self.audioRouter.enqueuePcm16(payload)
                }
            } else if kind == 3 {
                // Raw NV12 frame fallback
                if let bgra = self.convertNv12ToBgraPixelBuffer(payload) {
                    let cmTime = CMTime(value: ptsUs, timescale: 1_000_000)
                    self.cameraExtensionManager.publishFrame(
                        pixelBuffer: bgra,
                        orientationDegrees: orientationDeg,
                        ptsNanoseconds: ptsUs * 1_000
                    )
                    self.onDecodedVideoFrame?(bgra, cmTime)
                    self.updatePreview(from: bgra)
                }
            }

            self.readPacketMagic(on: connection)
        }
    }

    private nonisolated func convertNv12ToBgraPixelBuffer(_ nv12: Data) -> CVPixelBuffer? {
        let width: Int
        let height: Int
        if nv12.count == 1920 * 1080 * 3 / 2 {
            width = 1920; height = 1080
        } else if nv12.count == 1280 * 720 * 3 / 2 {
            width = 1280; height = 720
        } else {
            return nil
        }

        var nv12Buf: CVPixelBuffer?
        guard CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
            nil,
            &nv12Buf
        ) == kCVReturnSuccess, let nv12Buf else { return nil }

        CVPixelBufferLockBaseAddress(nv12Buf, [])
        let ySize = width * height
        nv12.withUnsafeBytes { raw in
            guard let src = raw.baseAddress else { return }
            if let yDst = CVPixelBufferGetBaseAddressOfPlane(nv12Buf, 0) {
                let dstStride = CVPixelBufferGetBytesPerRowOfPlane(nv12Buf, 0)
                for r in 0..<height {
                    memcpy(yDst.advanced(by: r * dstStride), src.advanced(by: r * width), width)
                }
            }
            if let uvDst = CVPixelBufferGetBaseAddressOfPlane(nv12Buf, 1) {
                let dstStride = CVPixelBufferGetBytesPerRowOfPlane(nv12Buf, 1)
                let uvSrc = src.advanced(by: ySize)
                for r in 0..<(height / 2) {
                    memcpy(uvDst.advanced(by: r * dstStride), uvSrc.advanced(by: r * width), width)
                }
            }
        }
        CVPixelBufferUnlockBaseAddress(nv12Buf, [])

        var bgraBuf: CVPixelBuffer?
        let attrs: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true
        ]
        guard CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            attrs as CFDictionary,
            &bgraBuf
        ) == kCVReturnSuccess, let bgraBuf else { return nil }

        let ci = CIImage(cvPixelBuffer: nv12Buf)
        ciContext.render(ci, to: bgraBuf)
        return bgraBuf
    }

    private nonisolated func updatePreview(from pixelBuffer: CVPixelBuffer) {
        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        guard let cgImg = ciContext.createCGImage(ciImage, from: ciImage.extent) else { return }
        let nsImg = NSImage(cgImage: cgImg, size: NSSize(width: cgImg.width, height: cgImg.height))

        Task { @MainActor in
            self.previewImage = nsImg
            self.frameCounter += 1
            let now = Date()
            if now.timeIntervalSince(self.lastFpsTick) >= 1.0 {
                self.receivedFps = self.frameCounter
                self.frameCounter = 0
                self.lastFpsTick = now
            }
        }
    }
}

// MARK: - Apple Silicon VideoToolbox H.264 Hardware Decoder

private final class H264HardwareDecoder: @unchecked Sendable {
    var onPixelBuffer: ((CVPixelBuffer, Int64) -> Void)?

    private var sps: Data?
    private var pps: Data?
    private var formatDesc: CMVideoFormatDescription?
    private var session: VTDecompressionSession?

    func reset() {
        if let session {
            VTDecompressionSessionInvalidate(session)
        }
        session = nil
        formatDesc = nil
        sps = nil
        pps = nil
    }

    func decodeAnnexBFrame(_ data: Data, ptsUs: Int64) {
        let nalus = splitAnnexBNalus(data)
        var videoNalus: [Data] = []
        var paramsChanged = false

        for nalu in nalus {
            guard let first = nalu.first else { continue }
            let naluType = first & 0x1F
            if naluType == 7 {
                if sps != nalu { paramsChanged = true }
                sps = nalu
            } else if naluType == 8 {
                if pps != nalu { paramsChanged = true }
                pps = nalu
            } else if naluType == 1 || naluType == 5 {
                videoNalus.append(nalu)
            }
        }

        if (session == nil || paramsChanged), let sps, let pps {
            if let old = session { VTDecompressionSessionInvalidate(old) }
            session = nil
            configureSession(sps: sps, pps: pps)
        }

        guard let session, let formatDesc, !videoNalus.isEmpty else { return }

        var avccData = Data()
        for nalu in videoNalus {
            var len = UInt32(nalu.count).bigEndian
            avccData.append(Data(bytes: &len, count: 4))
            avccData.append(nalu)
        }

        var blockBuffer: CMBlockBuffer?
        let status = avccData.withUnsafeBytes { rawBuf -> OSStatus in
            guard let base = rawBuf.baseAddress else { return kCMBlockBufferBadLengthParameterErr }
            var bb: CMBlockBuffer?
            let s1 = CMBlockBufferCreateWithMemoryBlock(
                allocator: kCFAllocatorDefault,
                memoryBlock: nil,
                blockLength: avccData.count,
                blockAllocator: kCFAllocatorDefault,
                customBlockSource: nil,
                offsetToData: 0,
                dataLength: avccData.count,
                flags: 0,
                blockBufferOut: &bb
            )
            guard s1 == kCMBlockBufferNoErr, let bb else { return s1 }
            let s2 = CMBlockBufferReplaceDataBytes(with: base, blockBuffer: bb, offsetIntoDestination: 0, dataLength: avccData.count)
            blockBuffer = bb
            return s2
        }

        guard status == kCMBlockBufferNoErr, let blockBuffer else { return }

        var sampleBuffer: CMSampleBuffer?
        var sampleSize = avccData.count
        var timing = CMSampleTimingInfo(
            duration: CMTime.invalid,
            presentationTimeStamp: CMTime(value: ptsUs, timescale: 1_000_000),
            decodeTimeStamp: CMTime.invalid
        )

        let sbStatus = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: blockBuffer,
            formatDescription: formatDesc,
            sampleCount: 1,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &sampleSize,
            sampleBufferOut: &sampleBuffer
        )

        guard sbStatus == noErr, let sampleBuffer else { return }

        VTDecompressionSessionDecodeFrame(
            session,
            sampleBuffer: sampleBuffer,
            flags: [._EnableAsynchronousDecompression],
            infoFlagsOut: nil
        ) { [weak self] status, _, imageBuffer, pts, _ in
            guard status == noErr, let pixelBuffer = imageBuffer else { return }
            let outPtsUs = Int64(CMTimeGetSeconds(pts) * 1_000_000.0)
            self?.onPixelBuffer?(pixelBuffer, outPtsUs)
        }
    }

    private func configureSession(sps: Data, pps: Data) {
        let spsBytes = [UInt8](sps)
        let ppsBytes = [UInt8](pps)
        var desc: CMVideoFormatDescription?

        let status: OSStatus = spsBytes.withUnsafeBufferPointer { spsPtr in
            ppsBytes.withUnsafeBufferPointer { ppsPtr in
                let ptrs: [UnsafePointer<UInt8>] = [spsPtr.baseAddress!, ppsPtr.baseAddress!]
                let sizes: [Int] = [spsBytes.count, ppsBytes.count]
                return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: kCFAllocatorDefault,
                    parameterSetCount: 2,
                    parameterSetPointers: ptrs,
                    parameterSetSizes: sizes,
                    nalUnitHeaderLength: 4,
                    formatDescriptionOut: &desc
                )
            }
        }

        guard status == noErr, let desc else { return }
        formatDesc = desc

        let attrs: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferMetalCompatibilityKey: true
        ]
        var decSession: VTDecompressionSession?
        let vtStatus = VTDecompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            formatDescription: desc,
            decoderSpecification: nil,
            imageBufferAttributes: attrs as CFDictionary,
            outputCallback: nil,
            decompressionSessionOut: &decSession
        )
        if vtStatus == noErr {
            session = decSession
        }
    }

    private func splitAnnexBNalus(_ data: Data) -> [Data] {
        let bytes = [UInt8](data)
        var startIndices: [(start: Int, prefixLen: Int)] = []
        var i = 0
        while i + 3 < bytes.count {
            if bytes[i] == 0 && bytes[i + 1] == 0 {
                if bytes[i + 2] == 1 {
                    startIndices.append((i, 3))
                    i += 3
                    continue
                } else if i + 3 < bytes.count && bytes[i + 2] == 0 && bytes[i + 3] == 1 {
                    startIndices.append((i, 4))
                    i += 4
                    continue
                }
            }
            i += 1
        }
        var nalus: [Data] = []
        for idx in 0..<startIndices.count {
            let naluStart = startIndices[idx].start + startIndices[idx].prefixLen
            let naluEnd = (idx + 1 < startIndices.count) ? startIndices[idx + 1].start : bytes.count
            if naluEnd > naluStart {
                nalus.append(Data(bytes[naluStart..<naluEnd]))
            }
        }
        return nalus
    }
}

// MARK: - Low-Latency PCM Audio Output

private final class PcmVirtualAudioPlayer: @unchecked Sendable {
    private let engine = AVAudioEngine()
    private let playerNode = AVAudioPlayerNode()
    private let pcmFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false)!
    private var running = false

    func start() {
        guard !running else { return }
        engine.attach(playerNode)
        engine.connect(playerNode, to: engine.mainMixerNode, format: pcmFormat)
        do {
            try engine.start()
            playerNode.play()
            running = true
        } catch {
            NSLog("[DroidLink][AV] AudioEngine start failed: \(error.localizedDescription)")
        }
    }

    func stop() {
        guard running else { return }
        playerNode.stop()
        engine.stop()
        running = false
    }

    func enqueuePcm16(_ data: Data) {
        guard running else { return }
        let sampleCount = data.count / 2
        guard sampleCount > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: pcmFormat, frameCapacity: AVAudioFrameCount(sampleCount)),
              let channelData = buffer.floatChannelData?[0] else { return }

        buffer.frameLength = AVAudioFrameCount(sampleCount)
        data.withUnsafeBytes { raw in
            let int16Ptr = raw.bindMemory(to: Int16.self)
            for i in 0..<sampleCount {
                channelData[i] = Float(int16Ptr[i]) / 32768.0
            }
        }
        playerNode.scheduleBuffer(buffer, completionHandler: nil)
    }
}

public struct VirtualAvBridgeView: View {
    @ObservedObject private var bridge: VirtualAvBridge
    @ObservedObject private var extManager: CameraExtensionManager
    private let deviceId: String

    public init(bridge: VirtualAvBridge, deviceId: String) {
        self.bridge = bridge
        self.extManager = bridge.cameraExtensionManager
        self.deviceId = deviceId
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Android Virtual Webcam (CMIO Extension)", systemImage: "video.fill")
                    .font(.headline)
                Spacer()
                Text(extManager.status.displayTitle)
                    .font(.caption.bold())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(statusColor.opacity(0.18)))
                    .foregroundStyle(statusColor)
                if bridge.isStreaming {
                    Text("\(bridge.receivedFps) FPS • \(bridge.orientationDegrees)°")
                        .font(.caption.bold())
                        .foregroundStyle(.green)
                }
            }

            HStack(spacing: 10) {
                Text(extManager.statusDetail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                Spacer()
                if extManager.status == .active {
                    Button("Uninstall Extension") {
                        extManager.deactivateExtension()
                    }
                    .buttonStyle(.bordered)
                } else {
                    Button("Install Camera Extension") {
                        extManager.activateExtension()
                    }
                    .buttonStyle(.borderedProminent)
                }
            }

            ZStack {
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color.black)
                    .frame(height: 220)
                if let img = bridge.previewImage {
                    Image(nsImage: img)
                        .resizable()
                        .scaledToFit()
                        .frame(height: 220)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                } else {
                    Text(bridge.isStreaming ? "Waiting for Android H.264 stream…" : "Camera preview inactive")
                        .foregroundStyle(.white.opacity(0.6))
                }
            }

            HStack(spacing: 12) {
                Picker("Camera", selection: $bridge.cameraFacing) {
                    Text("Back").tag("back")
                    Text("Front").tag("front")
                }
                .pickerStyle(.segmented)
                .frame(width: 130)
                .onChange(of: bridge.cameraFacing) { _, _ in bridge.updateStreamConfig(deviceId: deviceId) }

                Picker("Resolution", selection: $bridge.resolutionPreset) {
                    ForEach(WebcamResolutionPreset.allCases) { preset in
                        Text(preset.rawValue).tag(preset)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 130)
                .onChange(of: bridge.resolutionPreset) { _, _ in bridge.updateStreamConfig(deviceId: deviceId) }

                Toggle("Torch", isOn: $bridge.torchEnabled)
                    .onChange(of: bridge.torchEnabled) { _, _ in bridge.updateStreamConfig(deviceId: deviceId) }

                Toggle("Mute", isOn: $bridge.micMuted)
                    .onChange(of: bridge.micMuted) { _, _ in bridge.updateStreamConfig(deviceId: deviceId) }

                Spacer()

                if bridge.isStreaming {
                    Button("Stop Stream", role: .destructive) {
                        bridge.stopStream(deviceId: deviceId)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                } else {
                    Button("Mic Only") {
                        bridge.startVirtualMicOnly(deviceId: deviceId)
                    }
                    .buttonStyle(.bordered)

                    Button("Start Webcam + Mic") {
                        bridge.startStream(deviceId: deviceId)
                    }
                    .buttonStyle(.borderedProminent)
                }
            }

            Divider()

            VirtualMicDriverCardView(
                manager: bridge.virtualMicDriverManager,
                isStreamingAudio: bridge.isAudioStreaming
            )
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color(nsColor: .controlBackgroundColor)))
        .onAppear {
            extManager.refreshInstalledState()
            bridge.virtualMicDriverManager.refreshStatus()
        }
    }

    private var statusColor: Color {
        switch extManager.status {
        case .active: return .green
        case .pendingApproval: return .orange
        case .failed: return .red
        default: return .secondary
        }
    }
}
