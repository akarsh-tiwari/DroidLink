// Built with DroidLink by Vaibhav Tripathi.

import DroidLinkCore
import Foundation

#if os(iOS)
#if canImport(AVFoundation)
import AVFoundation
#endif
#if canImport(CoreMedia)
import CoreMedia
#endif
#if canImport(Network)
import Network
#endif
#if canImport(UIKit)
import UIKit
#endif
#if canImport(VideoToolbox)
import VideoToolbox
#endif

/// 24-byte big-endian `DLE3` Extended Display binary video header shared across macOS, Android, and iOS.
public struct IOSSidecarFrameHeader: Equatable, Sendable {
    public static let magic: UInt32 = 0x444C4533 // "DLE3"
    public static let byteCount: Int = 24
    public static let codecH264: UInt8 = 0
    public static let codecHEVC: UInt8 = 1
    public static let flagCodecConfig: UInt8 = 1 << 0
    public static let flagKeyframe: UInt8 = 1 << 1

    public let width: UInt16
    public let height: UInt16
    public let codec: UInt8
    public let flags: UInt8
    public let fps: UInt16
    public let ptsUs: Int64
    public let payloadLength: UInt32

    public var isHEVC: Bool { codec == Self.codecHEVC }
    public var isKeyframe: Bool { (flags & Self.flagKeyframe) != 0 }

    public static func decode(from data: Data) -> IOSSidecarFrameHeader? {
        guard data.count >= byteCount else { return nil }
        return data.withUnsafeBytes { raw -> IOSSidecarFrameHeader? in
            let magic = UInt32(bigEndian: raw.loadUnaligned(fromByteOffset: 0, as: UInt32.self))
            guard magic == Self.magic else { return nil }
            let width = UInt16(bigEndian: raw.loadUnaligned(fromByteOffset: 4, as: UInt16.self))
            let height = UInt16(bigEndian: raw.loadUnaligned(fromByteOffset: 6, as: UInt16.self))
            let codec = raw.loadUnaligned(fromByteOffset: 8, as: UInt8.self)
            guard codec == codecH264 || codec == codecHEVC else { return nil }
            let flags = raw.loadUnaligned(fromByteOffset: 9, as: UInt8.self)
            let fps = UInt16(bigEndian: raw.loadUnaligned(fromByteOffset: 10, as: UInt16.self))
            let ptsUs = Int64(bigEndian: raw.loadUnaligned(fromByteOffset: 12, as: Int64.self))
            let payloadLength = UInt32(bigEndian: raw.loadUnaligned(fromByteOffset: 20, as: UInt32.self))
            guard payloadLength <= 8 * 1024 * 1024 else { return nil }
            return IOSSidecarFrameHeader(
                width: width,
                height: height,
                codec: codec,
                flags: flags,
                fps: fps,
                ptsUs: ptsUs,
                payloadLength: payloadLength
            )
        }
    }
}

/// Pure Apple Pencil / multi-touch coordinate, pressure, and tilt mapper for iOS 16+ Sidecar Display.
public enum IOSSidecarStylusMapper {
    public static func makeTouchPayload(
        sessionId: String,
        action: String,
        pointerId: Int,
        location: CGPoint,
        bounds: CGSize,
        force: CGFloat,
        maxForce: CGFloat,
        altitudeAngle: CGFloat,
        azimuthAngle: CGFloat,
        isPencil: Bool
    ) -> ExtDisplayTouchPayload {
        let w = max(1.0, Double(bounds.width))
        let h = max(1.0, Double(bounds.height))
        let normX = min(1.0, max(0.0, Double(location.x) / w))
        let normY = min(1.0, max(0.0, Double(location.y) / h))

        let pressure: Double
        if isPencil && maxForce > 0 {
            pressure = min(1.0, max(0.0, Double(force / maxForce)))
        } else {
            pressure = 1.0
        }

        // Apple Pencil altitudeAngle: pi/2 = upright, 0 = flat against glass.
        let tiltFromVertical = max(0.0, min(Double.pi / 2.0, (Double.pi / 2.0) - Double(altitudeAngle)))
        let sinTilt = sin(tiltFromVertical)
        let tiltX = isPencil ? min(1.0, max(-1.0, sinTilt * cos(Double(azimuthAngle)))) : 0.0
        let tiltY = isPencil ? min(1.0, max(-1.0, sinTilt * sin(Double(azimuthAngle)))) : 0.0

        return ExtDisplayTouchPayload(
            sessionId: sessionId,
            action: action,
            pointerId: pointerId,
            normX: normX,
            normY: normY,
            pressure: pressure,
            tiltX: tiltX,
            tiltY: tiltY,
            toolType: isPencil ? "apple_pencil" : "finger"
        )
    }
}

/// `[FEAT-5]` iOS 16+ Wireless Second Display ("Sidecar") service using pinned mTLS 1.3 (`:47927`),
/// VideoToolbox / `AVSampleBufferDisplayLayer` HEVC/H.265 & H.264 zero-copy decoding, and Apple Pencil feedback.
@available(iOS 16.0, *)
@MainActor
public final class IOSSidecarDisplayService: ObservableObject, DroidLinkFeatureModule {
    @Published public private(set) var isActive: Bool = false
    @Published public private(set) var activeSessionId: String?
    @Published public private(set) var resolutionWidth: Int = 1920
    @Published public private(set) var resolutionHeight: Int = 1080
    @Published public private(set) var targetFps: Int = 60
    @Published public private(set) var liveFps: Double = 0
    @Published public private(set) var activeCodecLabel: String = "HEVC"
    @Published public private(set) var statusText: String = "Standby"
    @Published public private(set) var errorMessage: String?
    @Published public private(set) var lastPencilPressure: Double?

    public let handledTypes: Set<MessageType> = [
        .extDisplayConfig,
        .extDisplayStatus
    ]

    public nonisolated(unsafe) let displayLayer = AVSampleBufferDisplayLayer()

    private weak var router: DroidLinkTransportRouter?
    private let networkQueue = DispatchQueue(label: "com.droidlink.ios.sidecar.net", qos: .userInteractive)
    private var connection: NWConnection?
    private var targetHost: String?
    private var targetPort: UInt16 = DroidLinkPorts.extendedDisplayStreamPort
    private var expectedPeerFingerprint: String?
    private var localIdentity: SecIdentity?
    private var activeMacDeviceId: String?

    private var formatDescription: CMVideoFormatDescription?
    private var cachedVps: Data?
    private var cachedSps: Data?
    private var cachedPps: Data?
    private var framesInWindow: Int = 0
    private var fpsWindowStart: Date = Date()

    public init() {
        displayLayer.videoGravity = .resizeAspect
        displayLayer.backgroundColor = UIColor.black.cgColor
    }

    public func attach(router: DroidLinkTransportRouter, localIdentity: SecIdentity? = nil) {
        self.router = router
        self.localIdentity = localIdentity
    }

    public func configureTarget(
        host: String,
        port: UInt16 = DroidLinkPorts.extendedDisplayStreamPort,
        peerFingerprint: String?,
        macDeviceId: String?
    ) {
        self.targetHost = host
        self.targetPort = port
        self.expectedPeerFingerprint = peerFingerprint
        self.activeMacDeviceId = macDeviceId
    }

    public func startDisplaySession(width: Int = 1920, height: Int = 1080, fps: Int = 60, codec: String = "hevc") {
        let sessionId = activeSessionId ?? UUID().uuidString
        activeSessionId = sessionId
        resolutionWidth = width
        resolutionHeight = height
        targetFps = fps
        activeCodecLabel = codec.uppercased()
        errorMessage = nil
        statusText = "Connecting Sidecar mTLS…"

        Task { [weak self] in
            guard let self, let router = self.router else { return }
            let cfg = ExtDisplayConfigPayload(
                sessionId: sessionId,
                enabled: true,
                width: width,
                height: height,
                fps: fps,
                streamPort: Int(self.targetPort),
                codec: codec
            )
            try? await router.send(type: .extDisplayConfig, payload: cfg, toDeviceId: self.activeMacDeviceId)
        }
        connectStream()
    }

    public func stopDisplaySession(notifyMac: Bool = true) {
        let prevSessionId = activeSessionId
        connection?.cancel()
        connection = nil
        formatDescription = nil
        cachedVps = nil
        cachedSps = nil
        cachedPps = nil
        displayLayer.flushAndRemoveImage()

        isActive = false
        activeSessionId = nil
        liveFps = 0
        statusText = "Standby"

        if notifyMac, let prevSessionId, let router {
            let macId = activeMacDeviceId
            Task {
                let status = ExtDisplayStatusPayload(
                    sessionId: prevSessionId,
                    active: false,
                    message: "Disconnected by iOS"
                )
                try? await router.send(type: .extDisplayStatus, payload: status, toDeviceId: macId)
            }
        }
    }

    public func sendTouch(_ payload: ExtDisplayTouchPayload) {
        if payload.toolType == "apple_pencil" {
            lastPencilPressure = payload.pressure
        }
        let macId = activeMacDeviceId
        Task { [weak self] in
            guard let self, let router = self.router else { return }
            try? await router.send(type: .extDisplayTouch, payload: payload, toDeviceId: macId)
        }
    }

    public func handle(envelope: RawWireEnvelope) async {
        switch envelope.type {
        case .extDisplayConfig:
            guard let cfg = try? envelope.decodePayload(ExtDisplayConfigPayload.self) else { return }
            activeMacDeviceId = envelope.deviceId
            if cfg.enabled {
                activeSessionId = cfg.sessionId
                resolutionWidth = cfg.width
                resolutionHeight = cfg.height
                targetFps = cfg.fps
                targetPort = UInt16(clamping: cfg.streamPort)
                activeCodecLabel = cfg.codec.uppercased()
                errorMessage = nil
                connectStream()
            } else {
                stopDisplaySession(notifyMac: false)
            }

        case .extDisplayStatus:
            guard let status = try? envelope.decodePayload(ExtDisplayStatusPayload.self) else { return }
            if !status.active {
                errorMessage = status.message
                stopDisplaySession(notifyMac: false)
            } else {
                if status.actualWidth > 0 { resolutionWidth = status.actualWidth }
                if status.actualHeight > 0 { resolutionHeight = status.actualHeight }
                statusText = status.message ?? "Streaming"
            }

        default:
            break
        }
    }

    private func connectStream() {
        connection?.cancel()
        guard let host = targetHost, !host.isEmpty else {
            errorMessage = "No connected Mac host available for Sidecar stream."
            statusText = "Disconnected"
            return
        }
        guard let nwPort = NWEndpoint.Port(rawValue: targetPort) else { return }

        let tlsOptions = DroidLinkTLSParameters.makeTLSOptions(
            localIdentity: localIdentity,
            expectedPeerFingerprint: expectedPeerFingerprint,
            allowUnpinnedForPairing: false,
            verifyQueue: networkQueue
        )
        let tcpOptions = NWProtocolTCP.Options()
        tcpOptions.noDelay = true
        tcpOptions.enableKeepalive = true
        let params = NWParameters(tls: tlsOptions, tcp: tcpOptions)

        let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: params)
        conn.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch state {
                case .ready:
                    self.isActive = true
                    self.statusText = "Live · \(self.resolutionWidth)×\(self.resolutionHeight)"
                    self.errorMessage = nil
                    self.readNextFrameHeader(on: conn)
                case .failed(let err):
                    self.isActive = false
                    self.errorMessage = "Sidecar stream error: \(err.localizedDescription)"
                    self.statusText = "Connection failed"
                case .cancelled:
                    self.isActive = false
                default:
                    break
                }
            }
        }
        conn.start(queue: networkQueue)
        connection = conn
    }

    private func readNextFrameHeader(on conn: NWConnection) {
        conn.receive(minimumIncompleteLength: IOSSidecarFrameHeader.byteCount, maximumLength: IOSSidecarFrameHeader.byteCount) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let error {
                Task { @MainActor in
                    self.errorMessage = "Sidecar stream ended: \(error.localizedDescription)"
                    self.isActive = false
                }
                return
            }
            guard let data, let header = IOSSidecarFrameHeader.decode(from: data) else {
                if isComplete {
                    Task { @MainActor in self.stopDisplaySession(notifyMac: false) }
                }
                return
            }
            self.readFramePayload(on: conn, header: header)
        }
    }

    private func readFramePayload(on conn: NWConnection, header: IOSSidecarFrameHeader) {
        let len = Int(header.payloadLength)
        guard len > 0 else {
            readNextFrameHeader(on: conn)
            return
        }
        conn.receive(minimumIncompleteLength: len, maximumLength: len) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if error != nil || (data == nil && isComplete) {
                Task { @MainActor in self.stopDisplaySession(notifyMac: false) }
                return
            }
            if let payload = data {
                Task { @MainActor in
                    self.enqueueAnnexBFrame(payload, header: header)
                }
            }
            self.readNextFrameHeader(on: conn)
        }
    }

    private func enqueueAnnexBFrame(_ annexB: Data, header: IOSSidecarFrameHeader) {
        let nalus = splitAnnexBNALUs(annexB)
        guard !nalus.isEmpty else { return }

        var sliceNalus: [Data] = []
        if header.isHEVC {
            for nalu in nalus {
                guard let firstByte = nalu.first else { continue }
                let naluType = (firstByte >> 1) & 0x3F
                switch naluType {
                case 32: cachedVps = nalu
                case 33: cachedSps = nalu
                case 34: cachedPps = nalu
                default: sliceNalus.append(nalu)
                }
            }
            if let vps = cachedVps, let sps = cachedSps, let pps = cachedPps, formatDescription == nil || header.isKeyframe {
                formatDescription = makeHEVCFormatDescription(vps: vps, sps: sps, pps: pps)
            }
        } else {
            for nalu in nalus {
                guard let firstByte = nalu.first else { continue }
                let naluType = firstByte & 0x1F
                switch naluType {
                case 7: cachedSps = nalu
                case 8: cachedPps = nalu
                default: sliceNalus.append(nalu)
                }
            }
            if let sps = cachedSps, let pps = cachedPps, formatDescription == nil || header.isKeyframe {
                formatDescription = makeH264FormatDescription(sps: sps, pps: pps)
            }
        }

        guard let formatDescription, !sliceNalus.isEmpty else { return }

        var lengthPrefixed = Data()
        for nalu in sliceNalus {
            var beLen = UInt32(nalu.count).bigEndian
            withUnsafeBytes(of: &beLen) { lengthPrefixed.append(contentsOf: $0) }
            lengthPrefixed.append(nalu)
        }

        var blockBuffer: CMBlockBuffer?
        let byteCount = lengthPrefixed.count
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: byteCount,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: byteCount,
            flags: 0,
            blockBufferOut: &blockBuffer
        ) == kCMBlockBufferNoErr, let blockBuffer else { return }

        let copyStatus = lengthPrefixed.withUnsafeBytes { raw -> OSStatus in
            guard let base = raw.baseAddress else { return -1 }
            return CMBlockBufferReplaceDataBytes(
                with: base,
                blockBuffer: blockBuffer,
                offsetIntoDestination: 0,
                dataLength: byteCount
            )
        }
        guard copyStatus == kCMBlockBufferNoErr else { return }

        var sampleBuffer: CMSampleBuffer?
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: CMTimeScale(max(30, Int(header.fps)))),
            presentationTimeStamp: CMTime(value: header.ptsUs, timescale: 1_000_000),
            decodeTimeStamp: .invalid
        )
        var sampleSize = byteCount
        guard CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: blockBuffer,
            formatDescription: formatDescription,
            sampleCount: 1,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &sampleSize,
            sampleBufferOut: &sampleBuffer
        ) == noErr, let sampleBuffer else { return }

        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: true) {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(
                dict,
                Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
            )
        }

        if displayLayer.status == .failed {
            displayLayer.flush()
        }
        displayLayer.enqueue(sampleBuffer)

        framesInWindow += 1
        let now = Date()
        let dt = now.timeIntervalSince(fpsWindowStart)
        if dt >= 1.0 {
            liveFps = Double(framesInWindow) / dt
            framesInWindow = 0
            fpsWindowStart = now
            resolutionWidth = Int(header.width)
            resolutionHeight = Int(header.height)
            activeCodecLabel = header.isHEVC ? "HEVC" : "H.264"
        }
    }

    private func splitAnnexBNALUs(_ data: Data) -> [Data] {
        var result: [Data] = []
        let bytes = [UInt8](data)
        let count = bytes.count
        var i = 0
        var naluStart: Int?

        while i < count {
            var startCodeLen = 0
            if i + 3 < count && bytes[i] == 0 && bytes[i + 1] == 0 && bytes[i + 2] == 0 && bytes[i + 3] == 1 {
                startCodeLen = 4
            } else if i + 2 < count && bytes[i] == 0 && bytes[i + 1] == 0 && bytes[i + 2] == 1 {
                startCodeLen = 3
            }

            if startCodeLen > 0 {
                if let start = naluStart, i > start {
                    result.append(Data(bytes[start..<i]))
                }
                i += startCodeLen
                naluStart = i
            } else {
                i += 1
            }
        }
        if let start = naluStart, start < count {
            result.append(Data(bytes[start..<count]))
        }
        return result
    }

    private func makeHEVCFormatDescription(vps: Data, sps: Data, pps: Data) -> CMVideoFormatDescription? {
        var desc: CMVideoFormatDescription?
        let status: OSStatus = vps.withUnsafeBytes { vpsRaw in
            sps.withUnsafeBytes { spsRaw in
                pps.withUnsafeBytes { ppsRaw in
                    guard let vp = vpsRaw.baseAddress?.assumingMemoryBound(to: UInt8.self),
                          let sp = spsRaw.baseAddress?.assumingMemoryBound(to: UInt8.self),
                          let pp = ppsRaw.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                        return -1
                    }
                    let pointers: [UnsafePointer<UInt8>] = [vp, sp, pp]
                    let sizes: [Int] = [vps.count, sps.count, pps.count]
                    return CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                        allocator: kCFAllocatorDefault,
                        parameterSetCount: 3,
                        parameterSetPointers: pointers,
                        parameterSetSizes: sizes,
                        nalUnitHeaderLength: 4,
                        extensions: nil,
                        formatDescriptionOut: &desc
                    )
                }
            }
        }
        return status == noErr ? desc : nil
    }

    private func makeH264FormatDescription(sps: Data, pps: Data) -> CMVideoFormatDescription? {
        var desc: CMVideoFormatDescription?
        let status: OSStatus = sps.withUnsafeBytes { spsRaw in
            pps.withUnsafeBytes { ppsRaw in
                guard let sp = spsRaw.baseAddress?.assumingMemoryBound(to: UInt8.self),
                      let pp = ppsRaw.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                    return -1
                }
                let pointers: [UnsafePointer<UInt8>] = [sp, pp]
                let sizes: [Int] = [sps.count, pps.count]
                return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: kCFAllocatorDefault,
                    parameterSetCount: 2,
                    parameterSetPointers: pointers,
                    parameterSetSizes: sizes,
                    nalUnitHeaderLength: 4,
                    formatDescriptionOut: &desc
                )
            }
        }
        return status == noErr ? desc : nil
    }
}
#endif
