import Foundation
import AppKit
import SwiftUI
import Network
import VideoToolbox
import CoreMedia
import CoreVideo
import CoreImage
import AVFoundation

/// Low-latency LAN Webcam & Mic receiver for macOS.
/// - Signals Android via `av_stream_start` / `av_stream_offer` / `av_stream_stop` / `av_stream_config`.
/// - Receives framed packets `[kind:1][ptsUs:8][length:4][payload]` over TCP port 47924.
/// - Hardware-decodes H.264 Annex-B NALUs via Apple Silicon `VTDecompressionSession` -> `CVPixelBuffer`
///   (exposed via `onDecodedVideoFrame` callback for CoreMediaIO Camera Extension virtual webcam + live SwiftUI preview).
/// - Routes 48kHz 16-bit PCM audio into `AVAudioEngine` (ready for BlackHole 2ch virtual microphone routing).
@MainActor
public final class VirtualAvBridge: ObservableObject, DroidLinkFeatureModule {
    @Published public private(set) var isStreaming: Bool = false
    @Published public private(set) var activeSessionId: String?
    @Published public private(set) var previewImage: NSImage?
    @Published public private(set) var receivedFps: Int = 0
    @Published public var cameraFacing: String = "back"
    @Published public var torchEnabled: Bool = false
    @Published public var micMuted: Bool = false

    public let handledTypes: Set<MessageType> = [
        .avStreamStop,
        .avStreamAnswer,
        .avStreamIce
    ]

    /// Hook for CoreMediaIO DAL / Camera Extension virtual webcam frame publisher.
    public var onDecodedVideoFrame: ((CVPixelBuffer, CMTime) -> Void)?

    public static let mediaStreamPort: UInt16 = 47924

    private weak var router: DroidLinkTransportRouter?
    private var mediaListener: NWListener?
    private var activeMediaConnection: NWConnection?
    private let mediaQueue = DispatchQueue(label: "com.droidlink.macos.avbridge", qos: .userInteractive)
    private let decoder = H264HardwareDecoder()
    private let audioRouter = PcmVirtualAudioPlayer()
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private var frameCounter = 0
    private var lastFpsTick = Date()

    public init(router: DroidLinkTransportRouter? = nil) {
        self.router = router
        decoder.onPixelBuffer = { [weak self] pixelBuffer, ptsUs in
            guard let self else { return }
            let cmTime = CMTime(value: ptsUs, timescale: 1_000_000)
            self.onDecodedVideoFrame?(pixelBuffer, cmTime)
            self.updatePreview(from: pixelBuffer)
        }
    }

    public func attach(router: DroidLinkTransportRouter) {
        self.router = router
    }

    public func startStream(
        deviceId: String,
        video: Bool = true,
        audio: Bool = true,
        width: Int = 1280,
        height: Int = 720,
        fps: Int = 30,
        bitrateKbps: Int = 4000
    ) {
        let sessionId = UUID().uuidString
        activeSessionId = sessionId
        isStreaming = true

        startMediaListener()
        if audio {
            audioRouter.start()
        }

        let localIp = QRPairingController.discoverLocalIPv4Addresses().first ?? "127.0.0.1"
        let sdpDescriptor = "v=0\no=droidlink-mac 0 0 IN IP4 \(localIp)\nc=IN IP4 \(localIp)\nm=video \(Self.mediaStreamPort) TCP H264\na=audio:pcm16-48000-1\n"

        Task {
            try? await router?.send(
                type: .avStreamStart,
                payload: AvStreamStartPayload(
                    sessionId: sessionId,
                    video: video,
                    audio: audio,
                    cameraFacing: cameraFacing,
                    width: width,
                    height: height,
                    fps: fps,
                    bitrateKbps: bitrateKbps
                ),
                toDeviceId: deviceId
            )
            try? await router?.send(
                type: .avStreamOffer,
                payload: AvStreamSdpPayload(sessionId: sessionId, sdp: sdpDescriptor),
                toDeviceId: deviceId
            )
        }
    }

    public func stopStream(deviceId: String? = nil) {
        let sid = activeSessionId
        activeSessionId = nil
        isStreaming = false
        activeMediaConnection?.cancel()
        activeMediaConnection = nil
        mediaListener?.cancel()
        mediaListener = nil
        audioRouter.stop()
        decoder.reset()
        previewImage = nil
        receivedFps = 0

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

    public func updateStreamConfig(deviceId: String) {
        guard let sid = activeSessionId else { return }
        Task {
            try? await router?.send(
                type: .avStreamConfig,
                payload: AvStreamConfigPayload(
                    sessionId: sid,
                    cameraFacing: cameraFacing,
                    torchEnabled: torchEnabled,
                    zoomRatio: nil,
                    micMuted: micMuted
                ),
                toDeviceId: deviceId
            )
        }
    }

    public func handle(envelope: RawWireEnvelope) async {
        switch envelope.type {
        case .avStreamStop:
            stopStream(deviceId: nil)
        default:
            break
        }
    }

    // MARK: - Media Stream Socket Receiver

    private func startMediaListener() {
        mediaListener?.cancel()
        guard let port = NWEndpoint.Port(rawValue: Self.mediaStreamPort) else { return }
        do {
            let listener = try NWListener(using: .tcp, on: port)
            listener.newConnectionHandler = { [weak self] conn in
                Task { @MainActor [weak self] in
                    self?.attachMediaConnection(conn)
                }
            }
            listener.start(queue: mediaQueue)
            mediaListener = listener
        } catch {
            NSLog("[DroidLink][AV] Failed to bind media port \(Self.mediaStreamPort): \(error.localizedDescription)")
        }
    }

    private func attachMediaConnection(_ connection: NWConnection) {
        activeMediaConnection?.cancel()
        activeMediaConnection = connection
        connection.start(queue: mediaQueue)
        readPacketHeader(on: connection)
    }

    private func readPacketHeader(on connection: NWConnection) {
        // Packet header = 13 bytes: [kind: UInt8][ptsUs: Int64 BE][length: UInt32 BE]
        connection.receive(minimumIncompleteLength: 13, maximumLength: 13) { [weak self] data, _, isComplete, error in
            guard let self, let header = data, header.count == 13, error == nil else {
                if isComplete || error != nil { connection.cancel() }
                return
            }

            let kind = header[0]
            let ptsUs = header.subdata(in: 1..<9).withUnsafeBytes { $0.load(as: Int64.self).bigEndian }
            let payloadLen = Int(header.subdata(in: 9..<13).withUnsafeBytes { $0.load(as: UInt32.self).bigEndian })

            guard payloadLen > 0, payloadLen <= 2 * 1024 * 1024 else {
                connection.cancel()
                return
            }

            self.readPacketPayload(on: connection, kind: kind, ptsUs: ptsUs, length: payloadLen)
        }
    }

    private func readPacketPayload(on connection: NWConnection, kind: UInt8, ptsUs: Int64, length: Int) {
        connection.receive(minimumIncompleteLength: length, maximumLength: length) { [weak self] data, _, _, error in
            guard let self, let payload = data, payload.count == length, error == nil else {
                connection.cancel()
                return
            }

            if kind == 1 {
                // H.264 Annex-B video access unit
                self.decoder.decodeAnnexBFrame(payload, ptsUs: ptsUs)
            } else if kind == 2 {
                // 48kHz mono 16-bit PCM audio frame
                self.audioRouter.enqueuePcm16(payload)
            }

            self.readPacketHeader(on: connection)
        }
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

        for nalu in nalus {
            guard let first = nalu.first else { continue }
            let naluType = first & 0x1F
            if naluType == 7 {
                sps = nalu
            } else if naluType == 8 {
                pps = nalu
            } else if naluType == 1 || naluType == 5 {
                videoNalus.append(nalu)
            }
        }

        if session == nil, let sps, let pps {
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

// MARK: - Low-Latency PCM Audio Output (BlackHole Virtual Mic Ready)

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
    private let deviceId: String

    public init(bridge: VirtualAvBridge, deviceId: String) {
        self.bridge = bridge
        self.deviceId = deviceId
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Phone Webcam & Mic Bridge", systemImage: "video.fill")
                    .font(.headline)
                Spacer()
                if bridge.isStreaming {
                    Text("\(bridge.receivedFps) FPS • LIVE")
                        .font(.caption.bold())
                        .foregroundStyle(.green)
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
                .frame(width: 140)
                .onChange(of: bridge.cameraFacing) { _, _ in bridge.updateStreamConfig(deviceId: deviceId) }

                Toggle("Torch", isOn: $bridge.torchEnabled)
                    .onChange(of: bridge.torchEnabled) { _, _ in bridge.updateStreamConfig(deviceId: deviceId) }

                Toggle("Mute Mic", isOn: $bridge.micMuted)
                    .onChange(of: bridge.micMuted) { _, _ in bridge.updateStreamConfig(deviceId: deviceId) }

                Spacer()

                if bridge.isStreaming {
                    Button("Stop Stream", role: .destructive) {
                        bridge.stopStream(deviceId: deviceId)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                } else {
                    Button("Start Webcam + Mic") {
                        bridge.startStream(deviceId: deviceId)
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color(nsColor: .controlBackgroundColor)))
    }
}
