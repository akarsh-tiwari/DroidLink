import Foundation

public enum ReverseAudioCodecKind: UInt8, Codable, Sendable {
    case pcm16 = 1
    case opus = 2

    public var wireName: String {
        switch self {
        case .pcm16: return "pcm16"
        case .opus: return "opus"
        }
    }

    public static func fromWireName(_ name: String) -> ReverseAudioCodecKind {
        name.lowercased() == "opus" ? .opus : .pcm16
    }
}

public struct ReverseAudioPacket: Equatable, Sendable {
    public let codec: ReverseAudioCodecKind
    public let sequenceNumber: Int32
    public let ptsUs: Int64
    public let sampleRateHz: Int
    public let channels: Int
    public let flags: UInt8
    public let payload: Data

    public init(
        codec: ReverseAudioCodecKind,
        sequenceNumber: Int32,
        ptsUs: Int64,
        sampleRateHz: Int = 48_000,
        channels: Int = 2,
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

/// Byte-for-byte mirror of Android `ReverseAudioPacketCodec` (20-byte big-endian UDP framing).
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
        let scaledRate = UInt16(max(80, min(1920, packet.sampleRateHz / 100)))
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

        var lenBE = UInt16(packet.payload.count).bigEndian
        withUnsafeBytes(of: &lenBE) { data.append(contentsOf: $0) }

        data.append(packet.payload)
        return data
    }

    public static func decode(_ data: Data) -> ReverseAudioPacket? {
        guard data.count >= headerSizeBytes else { return nil }
        let base = data.startIndex
        guard data[base] == magic,
              let codec = ReverseAudioCodecKind(rawValue: data[base + 1]) else {
            return nil
        }

        let seq = data.subdata(in: (base + 2)..<(base + 6)).withUnsafeBytes {
            Int32(bigEndian: $0.loadUnaligned(as: Int32.self))
        }
        let ptsUs = data.subdata(in: (base + 6)..<(base + 14)).withUnsafeBytes {
            Int64(bigEndian: $0.loadUnaligned(as: Int64.self))
        }
        let scaledRate = Int(data.subdata(in: (base + 14)..<(base + 16)).withUnsafeBytes {
            UInt16(bigEndian: $0.loadUnaligned(as: UInt16.self))
        })
        let channels = Int(data[base + 16])
        let flags = data[base + 17]
        let payloadLen = Int(data.subdata(in: (base + 18)..<(base + 20)).withUnsafeBytes {
            UInt16(bigEndian: $0.loadUnaligned(as: UInt16.self))
        })

        guard (1...2).contains(channels),
              (80...1920).contains(scaledRate),
              payloadLen <= maxPayloadBytes,
              headerSizeBytes + payloadLen <= data.count else {
            return nil
        }

        let payload = data.subdata(in: (base + headerSizeBytes)..<(base + headerSizeBytes + payloadLen))
        return ReverseAudioPacket(
            codec: codec,
            sequenceNumber: seq,
            ptsUs: ptsUs,
            sampleRateHz: scaledRate * 100,
            channels: channels,
            flags: flags,
            payload: payload
        )
    }
}

public struct AudioJitterBufferStats: Equatable, Sendable {
    public let bufferedPackets: Int
    public let jitterMs: Double
    public let droppedLatePackets: Int
    public let overflowDrops: Int
    public let underrunCount: Int
    public let packetLossCount: Int
    public let primed: Bool
}

/// Deterministic sequence-ordered jitter buffer matching Android `AudioJitterBuffer`.
public final class AudioJitterBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var targetDepth: Int
    private let maxDepth: Int
    private var queue: [Int32: ReverseAudioPacket] = [:]
    private var nextExpectedSeq: Int32?
    private var primed: Bool = false

    private var lastArrivalMs: Int64?
    private var lastPtsUs: Int64?
    private var jitterEstimateMs: Double = 0.0

    private var droppedLatePackets: Int = 0
    private var overflowDrops: Int = 0
    private var underrunCount: Int = 0
    private var packetLossCount: Int = 0

    public init(targetDepthPackets: Int = 3, maxDepthPackets: Int = 16) {
        self.maxDepth = max(2, maxDepthPackets)
        self.targetDepth = max(1, min(targetDepthPackets, self.maxDepth))
    }

    public func setTargetDepthPackets(_ depth: Int) {
        lock.lock()
        targetDepth = max(1, min(depth, maxDepth))
        lock.unlock()
    }

    public func reset() {
        lock.lock()
        queue.removeAll()
        nextExpectedSeq = nil
        primed = false
        lastArrivalMs = nil
        lastPtsUs = nil
        jitterEstimateMs = 0.0
        droppedLatePackets = 0
        overflowDrops = 0
        underrunCount = 0
        packetLossCount = 0
        lock.unlock()
    }

    @discardableResult
    public func push(_ packet: ReverseAudioPacket, arrivalTimeMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) -> Bool {
        lock.lock()
        defer { lock.unlock() }

        if (packet.flags & ReverseAudioPacketCodec.flagReset) != 0 {
            queue.removeAll()
            nextExpectedSeq = packet.sequenceNumber
            primed = false
        }

        if let prevArrival = lastArrivalMs, let prevPts = lastPtsUs {
            let arrivalDeltaMs = Double(arrivalTimeMs - prevArrival)
            let ptsDeltaMs = Double(packet.ptsUs - prevPts) / 1000.0
            let transitDiff = abs(arrivalDeltaMs - ptsDeltaMs)
            jitterEstimateMs += (transitDiff - jitterEstimateMs) / 16.0
        }
        lastArrivalMs = arrivalTimeMs
        lastPtsUs = packet.ptsUs

        if let expected = nextExpectedSeq, packet.sequenceNumber < expected {
            droppedLatePackets += 1
            return false
        }

        queue[packet.sequenceNumber] = packet

        while queue.count > maxDepth, let minKey = queue.keys.min() {
            queue.removeValue(forKey: minKey)
            overflowDrops += 1
            if let expected = nextExpectedSeq, minKey >= expected {
                nextExpectedSeq = minKey &+ 1
            }
        }
        return true
    }

    public func pop() -> ReverseAudioPacket? {
        lock.lock()
        defer { lock.unlock() }

        if queue.isEmpty {
            if primed {
                underrunCount += 1
                primed = false
            }
            return nil
        }

        if !primed {
            guard queue.count >= targetDepth else { return nil }
            primed = true
            if nextExpectedSeq == nil {
                nextExpectedSeq = queue.keys.min()
            }
        }

        guard let expected = nextExpectedSeq ?? queue.keys.min() else { return nil }
        nextExpectedSeq = expected

        if let exact = queue.removeValue(forKey: expected) {
            nextExpectedSeq = expected &+ 1
            return exact
        }

        if let firstAvailable = queue.keys.min(), firstAvailable > expected {
            if queue.count >= targetDepth {
                packetLossCount += Int(firstAvailable - expected)
                let next = queue.removeValue(forKey: firstAvailable)
                nextExpectedSeq = firstAvailable &+ 1
                return next
            } else {
                underrunCount += 1
                return nil
            }
        }

        if let fallbackKey = queue.keys.min(), let fallback = queue.removeValue(forKey: fallbackKey) {
            nextExpectedSeq = fallbackKey &+ 1
            return fallback
        }
        return nil
    }

    public func stats() -> AudioJitterBufferStats {
        lock.lock()
        defer { lock.unlock() }
        return AudioJitterBufferStats(
            bufferedPackets: queue.count,
            jitterMs: jitterEstimateMs,
            droppedLatePackets: droppedLatePackets,
            overflowDrops: overflowDrops,
            underrunCount: underrunCount,
            packetLossCount: packetLossCount,
            primed: primed
        )
    }
}
