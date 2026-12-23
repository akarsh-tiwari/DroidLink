import DroidLinkCore
import Foundation

public typealias ReverseAudioCodecKind = ReverseAudioCodec

public extension ReverseAudioCodec {
    static func fromWireName(_ name: String) -> ReverseAudioCodec {
        name.lowercased() == "opus" ? .opus : .pcm16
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

    public init(
        bufferedPackets: Int,
        jitterMs: Double,
        droppedLatePackets: Int,
        overflowDrops: Int,
        underrunCount: Int,
        packetLossCount: Int,
        primed: Bool
    ) {
        self.bufferedPackets = bufferedPackets
        self.jitterMs = jitterMs
        self.droppedLatePackets = droppedLatePackets
        self.overflowDrops = overflowDrops
        self.underrunCount = underrunCount
        self.packetLossCount = packetLossCount
        self.primed = primed
    }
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
