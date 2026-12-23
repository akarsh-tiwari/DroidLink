// Built with DroidLink by Vaibhav Tripathi.

import Foundation
import Network
#if canImport(AVFoundation)
import AVFoundation
#endif
#if canImport(Combine)
import Combine
#endif

public enum ReverseAudioCodec: UInt8, Sendable, Equatable {
    case pcm16 = 1
    case opus = 2

    public var wireName: String {
        switch self {
        case .pcm16: return "pcm16"
        case .opus: return "opus"
        }
    }
}

public struct ReverseAudioPacket: Sendable, Equatable {
    public let codec: ReverseAudioCodec
    public let sequenceNumber: Int32
    public let ptsUs: Int64
    public let sampleRateHz: Int
    public let channels: Int
    public let flags: UInt8
    public let payload: Data

    public init(
        codec: ReverseAudioCodec,
        sequenceNumber: Int32,
        ptsUs: Int64,
        sampleRateHz: Int,
        channels: Int,
        flags: UInt8 = 0,
        payload: Data
    ) {
        self.codec = codec
        self.sequenceNumber = sequenceNumber
        self.ptsUs = ptsUs
        self.sampleRateHz = sampleRateHz
        self.channels = channels
        self.flags = flags
        self.payload = payload
    }
}

/// Binary codec matching Android's 20-byte big-endian `ReverseAudioPacketCodec` (`0xD2` magic).
public enum ReverseAudioPacketCodec {
    public static let magic: UInt8 = 0xD2
    public static let headerSizeBytes: Int = 20
    public static let maxPayloadBytes: Int = 8_192
    public static let flagSilence: UInt8 = 1 << 0
    public static let flagReset: UInt8 = 1 << 1

    public static func encode(_ packet: ReverseAudioPacket) -> Data? {
        guard packet.payload.count <= maxPayloadBytes, (1...2).contains(packet.channels) else {
            return nil
        }
        let scaledRate = UInt16(clamping: max(80, min(1920, packet.sampleRateHz / 100)))
        let payloadLen = UInt16(clamping: packet.payload.count)

        var data = Data(capacity: headerSizeBytes + packet.payload.count)
        data.append(magic)
        data.append(packet.codec.rawValue)

        var seqBE = packet.sequenceNumber.bigEndian
        withUnsafeBytes(of: &seqBE) { data.append(contentsOf: $0) }

        var ptsBE = packet.ptsUs.bigEndian
        withUnsafeBytes(of: &ptsBE) { data.append(contentsOf: $0) }

        var rateBE = scaledRate.bigEndian
        withUnsafeBytes(of: &rateBE) { data.append(contentsOf: $0) }

        data.append(UInt8(packet.channels))
        data.append(packet.flags)

        var lenBE = payloadLen.bigEndian
        withUnsafeBytes(of: &lenBE) { data.append(contentsOf: $0) }

        data.append(packet.payload)
        return data
    }

    private static func readUInt16BE(_ bytes: UnsafeBufferPointer<UInt8>, offset: Int) -> UInt16 {
        let high: UInt16 = UInt16(bytes[offset]) << 8
        let low: UInt16 = UInt16(bytes[offset + 1])
        return high | low
    }

    private static func readUInt32BE(_ bytes: UnsafeBufferPointer<UInt8>, offset: Int) -> UInt32 {
        var value: UInt32 = 0
        for index in 0..<4 {
            let shifted: UInt32 = value << 8
            let nextByte: UInt32 = UInt32(bytes[offset + index])
            value = shifted | nextByte
        }
        return value
    }

    private static func readUInt64BE(_ bytes: UnsafeBufferPointer<UInt8>, offset: Int) -> UInt64 {
        var value: UInt64 = 0
        for index in 0..<8 {
            let shifted: UInt64 = value << 8
            let nextByte: UInt64 = UInt64(bytes[offset + index])
            value = shifted | nextByte
        }
        return value
    }

    public static func decode(_ data: Data) -> ReverseAudioPacket? {
        guard data.count >= headerSizeBytes else { return nil }

        var decodedCodec: ReverseAudioCodec?
        var seq: Int32 = 0
        var pts: Int64 = 0
        var scaledRate: Int = 0
        var channels: Int = 0
        var flags: UInt8 = 0
        var payloadLen: Int = 0

        let headerValid: Bool = data.withUnsafeBytes { raw in
            let bytes: UnsafeBufferPointer<UInt8> = raw.bindMemory(to: UInt8.self)
            guard bytes.count >= headerSizeBytes else { return false }
            guard bytes[0] == magic else { return false }
            guard let codec = ReverseAudioCodec(rawValue: bytes[1]) else { return false }

            decodedCodec = codec
            seq = Int32(bitPattern: readUInt32BE(bytes, offset: 2))
            pts = Int64(bitPattern: readUInt64BE(bytes, offset: 6))
            scaledRate = Int(readUInt16BE(bytes, offset: 14))
            channels = Int(bytes[16])
            flags = bytes[17]
            payloadLen = Int(readUInt16BE(bytes, offset: 18))
            return true
        }

        guard headerValid, let codec = decodedCodec else { return nil }
        guard (1...2).contains(channels),
              (80...1920).contains(scaledRate),
              payloadLen <= maxPayloadBytes,
              headerSizeBytes + payloadLen <= data.count else {
            return nil
        }

        let payloadEnd: Int = headerSizeBytes + payloadLen
        let payload: Data = data.subdata(in: headerSizeBytes..<payloadEnd)
        return ReverseAudioPacket(
            codec: codec,
            sequenceNumber: seq,
            ptsUs: pts,
            sampleRateHz: scaledRate * 100,
            channels: channels,
            flags: flags,
            payload: payload
        )
    }
}

/// Cross-platform unity-gain `tanhf` soft-limiter matching Android (`ScreenMirrorService`)
/// and macOS CoreAudio HAL (`DroidLinkAudioDriver.c`).
public enum ReverseAudioSoftLimiter {
    public static let knee: Float = 0.85
    public static let headroom: Float = 0.135

    @inlinable
    public static func process(_ sample: Float) -> Float {
        guard sample.isFinite else { return 0.0 }
        let absVal = abs(sample)
        if absVal <= knee {
            return sample
        }
        let limited = knee + headroom * tanhf((absVal - knee) / headroom)
        return sample < 0 ? -limited : limited
    }
}

/// Receives Mac-to-iPhone/iPad Reverse Audio UDP packets (port 47929) and plays them
/// through AVAudioEngine with unity-gain staging and `tanhf` soft-limiter protection.
@MainActor
public final class ReverseAudioReceiver: ObservableObject, DroidLinkFeatureModule {
    public let handledTypes: Set<MessageType> = [
        .reverseAudioStart,
        .reverseAudioStop,
        .reverseAudioConfig
    ]

    @Published public private(set) var isReceiving: Bool = false
    @Published public private(set) var activeSessionId: String?
    @Published public private(set) var packetsReceived: Int = 0
    @Published public private(set) var droppedPackets: Int = 0
    @Published public private(set) var peakLevel: Float = 0
    @Published public var volume: Float = 1.0 {
        didSet {
            let clamped = max(0.0, min(1.0, volume))
            if clamped != volume { volume = clamped }
            #if canImport(AVFoundation)
            playerNode?.volume = isMuted ? 0.0 : clamped
            #endif
        }
    }
    @Published public var isMuted: Bool = false {
        didSet {
            #if canImport(AVFoundation)
            playerNode?.volume = isMuted ? 0.0 : volume
            #endif
        }
    }

    private weak var router: DroidLinkTransportRouter?
    private let networkQueue = DispatchQueue(label: "com.droidlink.ios.reverseaudio.udp", qos: .userInteractive)
    private var udpListener: NWListener?
    private var activeConnections: [NWConnection] = []
    private var lastSequenceNumber: Int32?

    #if canImport(AVFoundation)
    private var audioEngine: AVAudioEngine?
    private var playerNode: AVAudioPlayerNode?
    private var audioFormat: AVAudioFormat?
    #endif

    public init() {}

    public func attach(router: DroidLinkTransportRouter) {
        self.router = router
    }

    public func handle(envelope: RawWireEnvelope) async {
        switch envelope.type {
        case .reverseAudioStart:
            guard let req = try? envelope.decodePayload(ReverseAudioStartPayload.self) else { return }
            let port = UInt16(clamping: req.targetUdpPort > 0 ? req.targetUdpPort : Int(DroidLinkPorts.reverseAudioPort))
            startListening(
                sessionId: req.sessionId,
                port: port,
                sampleRateHz: req.sampleRateHz,
                channels: req.channels
            )
        case .reverseAudioStop:
            stop()
        case .reverseAudioConfig:
            guard let cfg = try? envelope.decodePayload(ReverseAudioConfigPayload.self) else { return }
            if let v = cfg.volume {
                volume = Float(max(0.0, min(1.0, v)))
            }
            if let muted = cfg.muted {
                isMuted = muted
            }
        default:
            break
        }
    }

    public func startListening(
        sessionId: String,
        port: UInt16 = DroidLinkPorts.reverseAudioPort,
        sampleRateHz: Int = 48_000,
        channels: Int = 2
    ) {
        stop()
        activeSessionId = sessionId
        packetsReceived = 0
        droppedPackets = 0
        lastSequenceNumber = nil

        configureAudioEngine(sampleRateHz: sampleRateHz, channels: channels)

        do {
            let nwPort = NWEndpoint.Port(rawValue: port) ?? NWEndpoint.Port(rawValue: DroidLinkPorts.reverseAudioPort)!
            let listener = try NWListener(using: .udp, on: nwPort)
            listener.newConnectionHandler = { [weak self] connection in
                self?.acceptUdpConnection(connection)
            }
            listener.stateUpdateHandler = { [weak self] state in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if case .ready = state {
                        self.isReceiving = true
                    } else if case .failed = state {
                        self.isReceiving = false
                    }
                }
            }
            listener.start(queue: networkQueue)
            udpListener = listener
            isReceiving = true
        } catch {
            isReceiving = false
        }
    }

    public func stop() {
        udpListener?.cancel()
        udpListener = nil
        for conn in activeConnections {
            conn.cancel()
        }
        activeConnections.removeAll()
        #if canImport(AVFoundation)
        playerNode?.stop()
        audioEngine?.stop()
        playerNode = nil
        audioEngine = nil
        audioFormat = nil
        #endif
        isReceiving = false
        activeSessionId = nil
        peakLevel = 0
    }

    private nonisolated func acceptUdpConnection(_ connection: NWConnection) {
        connection.start(queue: networkQueue)
        Task { @MainActor [weak self] in
            self?.activeConnections.append(connection)
        }
        receiveNextDatagram(on: connection)
    }

    private nonisolated func receiveNextDatagram(on connection: NWConnection) {
        connection.receiveMessage { [weak self] data, _, _, error in
            guard let self else { return }
            if let data, !data.isEmpty, let packet = ReverseAudioPacketCodec.decode(data) {
                Task { @MainActor [weak self] in
                    self?.processDecodedPacket(packet)
                }
            }
            if error == nil {
                self.receiveNextDatagram(on: connection)
            }
        }
    }

    private func processDecodedPacket(_ packet: ReverseAudioPacket) {
        if (packet.flags & ReverseAudioPacketCodec.flagReset) != 0 {
            lastSequenceNumber = nil
        }
        if let lastSeq = lastSequenceNumber {
            if packet.sequenceNumber <= lastSeq {
                droppedPackets += 1
                return
            }
            if packet.sequenceNumber > lastSeq + 1 {
                droppedPackets += Int(packet.sequenceNumber - lastSeq - 1)
            }
        }
        lastSequenceNumber = packet.sequenceNumber
        packetsReceived += 1

        guard packet.codec == .pcm16 else { return }
        guard (packet.flags & ReverseAudioPacketCodec.flagSilence) == 0 else {
            peakLevel = 0
            return
        }
        schedulePcm16Buffer(packet)
    }

    private func configureAudioEngine(sampleRateHz: Int, channels: Int) {
        #if canImport(AVFoundation)
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        try? session.setPreferredSampleRate(Double(sampleRateHz))
        try? session.setPreferredIOBufferDuration(0.010)
        try? session.setActive(true)
        #endif

        let clampedChannels = AVAudioChannelCount(max(1, min(2, channels)))
        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: Double(sampleRateHz),
            channels: clampedChannels,
            interleaved: false
        ) else { return }

        let engine = AVAudioEngine()
        let node = AVAudioPlayerNode()
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        node.volume = isMuted ? 0.0 : volume

        do {
            try engine.start()
            node.play()
            self.audioEngine = engine
            self.playerNode = node
            self.audioFormat = format
        } catch {
            self.audioEngine = nil
            self.playerNode = nil
            self.audioFormat = nil
        }
        #endif
    }

    private func schedulePcm16Buffer(_ packet: ReverseAudioPacket) {
        #if canImport(AVFoundation)
        if audioFormat == nil ||
            Int(audioFormat?.sampleRate ?? 0) != packet.sampleRateHz ||
            Int(audioFormat?.channelCount ?? 0) != packet.channels {
            configureAudioEngine(sampleRateHz: packet.sampleRateHz, channels: packet.channels)
        }
        guard let format = audioFormat, let node = playerNode else { return }

        let channels = max(1, min(2, packet.channels))
        let bytesPerFrame = channels * MemoryLayout<Int16>.size
        let frameCount = packet.payload.count / bytesPerFrame
        guard frameCount > 0 else { return }

        guard let pcmBuffer = AVAudioPCMBuffer(
            pcmFormat: format,
            frameCapacity: AVAudioFrameCount(frameCount)
        ) else { return }
        pcmBuffer.frameLength = AVAudioFrameCount(frameCount)

        guard let channelData = pcmBuffer.floatChannelData else { return }
        var localPeak: Float = 0

        packet.payload.withUnsafeBytes { raw in
            let samples = raw.bindMemory(to: Int16.self)
            for frame in 0..<frameCount {
                for ch in 0..<channels {
                    let idx = frame * channels + ch
                    let rawLE = Int16(littleEndian: samples[idx])
                    let normalized = Float(rawLE) / 32768.0
                    let limited = ReverseAudioSoftLimiter.process(normalized)
                    channelData[ch][frame] = limited
                    let mag = abs(limited)
                    if mag > localPeak { localPeak = mag }
                }
            }
        }

        peakLevel = localPeak
        if let engine = audioEngine, !engine.isRunning {
            try? engine.start()
        }
        if !node.isPlaying {
            node.play()
        }
        node.scheduleBuffer(pcmBuffer, completionHandler: nil)
        #endif
    }
}
