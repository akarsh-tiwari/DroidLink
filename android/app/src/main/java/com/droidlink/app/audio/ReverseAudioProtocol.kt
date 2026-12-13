package com.droidlink.app.audio

import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.TreeMap
import kotlin.math.abs

enum class ReverseAudioCodec(val wireByte: Byte, val wireName: String) {
    PCM16(1, "pcm16"),
    OPUS(2, "opus");

    companion object {
        fun fromWireByte(b: Byte): ReverseAudioCodec? = entries.firstOrNull { it.wireByte == b }
        fun fromWireName(name: String): ReverseAudioCodec =
            entries.firstOrNull { it.wireName.equals(name, ignoreCase = true) } ?: PCM16
    }
}

data class ReverseAudioPacket(
    val codec: ReverseAudioCodec,
    val sequenceNumber: Int,
    val ptsUs: Long,
    val sampleRateHz: Int,
    val channels: Int,
    val flags: Int = 0,
    val payload: ByteArray
) {
    override fun equals(other: Any?): Boolean {
        if (this === other) return true
        if (other !is ReverseAudioPacket) return false
        return codec == other.codec &&
            sequenceNumber == other.sequenceNumber &&
            ptsUs == other.ptsUs &&
            sampleRateHz == other.sampleRateHz &&
            channels == other.channels &&
            flags == other.flags &&
            payload.contentEquals(other.payload)
    }

    override fun hashCode(): Int {
        var result = codec.hashCode()
        result = 31 * result + sequenceNumber
        result = 31 * result + ptsUs.hashCode()
        result = 31 * result + sampleRateHz
        result = 31 * result + channels
        result = 31 * result + flags
        result = 31 * result + payload.contentHashCode()
        return result
    }
}

/**
 * Compact 20-byte big-endian binary framing for Mac -> Android reverse audio UDP packets.
 *
 * Layout:
 *   [0]     magic (0xD2)
 *   [1]     codec (1 = PCM16, 2 = Opus)
 *   [2..5]  sequenceNumber (Int32 BE)
 *   [6..13] ptsUs (Int64 BE)
 *   [14..15] sampleRateHz / 100 (UInt16 BE, e.g. 480 = 48000 Hz)
 *   [16]    channels (UInt8: 1 or 2)
 *   [17]    flags (UInt8: bit 0 = silence/DTX, bit 1 = stream reset)
 *   [18..19] payloadLength (UInt16 BE, max 8192 bytes)
 *   [20..]  encoded audio frame
 */
object ReverseAudioPacketCodec {
    const val MAGIC: Byte = 0xD2.toByte()
    const val HEADER_SIZE_BYTES: Int = 20
    const val MAX_PAYLOAD_BYTES: Int = 8_192
    const val FLAG_SILENCE: Int = 1 shl 0
    const val FLAG_RESET: Int = 1 shl 1

    fun encode(packet: ReverseAudioPacket): ByteArray {
        require(packet.payload.size <= MAX_PAYLOAD_BYTES) {
            "Audio payload exceeds max UDP frame size (${packet.payload.size} > $MAX_PAYLOAD_BYTES)"
        }
        require(packet.channels in 1..2) { "Unsupported channel count: ${packet.channels}" }
        val scaledRate = (packet.sampleRateHz / 100).coerceIn(80, 1920)
        val bb = ByteBuffer.allocate(HEADER_SIZE_BYTES + packet.payload.size).order(ByteOrder.BIG_ENDIAN)
        bb.put(MAGIC)
        bb.put(packet.codec.wireByte)
        bb.putInt(packet.sequenceNumber)
        bb.putLong(packet.ptsUs)
        bb.putShort(scaledRate.toShort())
        bb.put(packet.channels.toByte())
        bb.put((packet.flags and 0xFF).toByte())
        bb.putShort(packet.payload.size.toShort())
        bb.put(packet.payload)
        return bb.array()
    }

    fun decode(bytes: ByteArray, length: Int = bytes.size): ReverseAudioPacket? {
        if (length < HEADER_SIZE_BYTES || length > bytes.size) return null
        if (bytes[0] != MAGIC) return null
        val codec = ReverseAudioCodec.fromWireByte(bytes[1]) ?: return null

        val bb = ByteBuffer.wrap(bytes, 2, HEADER_SIZE_BYTES - 2).order(ByteOrder.BIG_ENDIAN)
        val seq = bb.int
        val ptsUs = bb.long
        val scaledRate = bb.short.toInt() and 0xFFFF
        val channels = bb.get().toInt() and 0xFF
        val flags = bb.get().toInt() and 0xFF
        val payloadLen = bb.short.toInt() and 0xFFFF

        if (channels !in 1..2) return null
        if (scaledRate < 80 || scaledRate > 1920) return null
        if (payloadLen > MAX_PAYLOAD_BYTES) return null
        if (HEADER_SIZE_BYTES + payloadLen > length) return null

        val payload = bytes.copyOfRange(HEADER_SIZE_BYTES, HEADER_SIZE_BYTES + payloadLen)
        return ReverseAudioPacket(
            codec = codec,
            sequenceNumber = seq,
            ptsUs = ptsUs,
            sampleRateHz = scaledRate * 100,
            channels = channels,
            flags = flags,
            payload = payload
        )
    }
}

data class JitterBufferStats(
    val bufferedPackets: Int,
    val jitterMs: Double,
    val droppedLatePackets: Int,
    val overflowDrops: Int,
    val underrunCount: Int,
    val packetLossCount: Int,
    val primed: Boolean
)

/**
 * Deterministic sequence-ordered jitter buffer for real-time audio playout.
 * Reorders out-of-order UDP packets, smooths Wi-Fi arrival jitter via configurable target depth,
 * drops overly late packets, and caps worst-case latency on bursts.
 */
class AudioJitterBuffer(
    targetDepthPackets: Int = 3,
    private val maxDepthPackets: Int = 16
) {
    @Volatile
    private var targetDepth: Int = targetDepthPackets.coerceIn(1, maxDepthPackets)

    private val queue = TreeMap<Int, ReverseAudioPacket>()
    private var nextExpectedSeq: Int? = null
    private var primed: Boolean = false

    private var lastArrivalMs: Long? = null
    private var lastPtsUs: Long? = null
    private var jitterEstimateMs: Double = 0.0

    private var droppedLatePackets: Int = 0
    private var overflowDrops: Int = 0
    private var underrunCount: Int = 0
    private var packetLossCount: Int = 0

    @Synchronized
    fun setTargetDepthPackets(depth: Int) {
        targetDepth = depth.coerceIn(1, maxDepthPackets)
    }

    @Synchronized
    fun reset() {
        queue.clear()
        nextExpectedSeq = null
        primed = false
        lastArrivalMs = null
        lastPtsUs = null
        jitterEstimateMs = 0.0
        droppedLatePackets = 0
        overflowDrops = 0
        underrunCount = 0
        packetLossCount = 0
    }

    @Synchronized
    fun push(packet: ReverseAudioPacket, arrivalTimeMs: Long = System.currentTimeMillis()): Boolean {
        if ((packet.flags and ReverseAudioPacketCodec.FLAG_RESET) != 0) {
            queue.clear()
            nextExpectedSeq = packet.sequenceNumber
            primed = false
        }

        // RFC 3550 interarrival jitter smoothing: J += (|D| - J) / 16
        val prevArrival = lastArrivalMs
        val prevPts = lastPtsUs
        if (prevArrival != null && prevPts != null) {
            val arrivalDeltaMs = (arrivalTimeMs - prevArrival).toDouble()
            val ptsDeltaMs = (packet.ptsUs - prevPts).toDouble() / 1000.0
            val transitDiff = abs(arrivalDeltaMs - ptsDeltaMs)
            jitterEstimateMs += (transitDiff - jitterEstimateMs) / 16.0
        }
        lastArrivalMs = arrivalTimeMs
        lastPtsUs = packet.ptsUs

        val expected = nextExpectedSeq
        if (expected != null && packet.sequenceNumber < expected) {
            droppedLatePackets++
            return false
        }

        queue[packet.sequenceNumber] = packet

        while (queue.size > maxDepthPackets) {
            val firstKey = queue.firstKey()
            queue.remove(firstKey)
            overflowDrops++
            if (nextExpectedSeq != null && firstKey >= nextExpectedSeq!!) {
                nextExpectedSeq = firstKey + 1
            }
        }
        return true
    }

    @Synchronized
    fun pop(): ReverseAudioPacket? {
        if (queue.isEmpty()) {
            if (primed) {
                underrunCount++
                primed = false
            }
            return null
        }

        if (!primed) {
            if (queue.size < targetDepth) {
                return null
            }
            primed = true
            if (nextExpectedSeq == null) {
                nextExpectedSeq = queue.firstKey()
            }
        }

        val expected = nextExpectedSeq ?: queue.firstKey().also { nextExpectedSeq = it }
        val exact = queue.remove(expected)
        if (exact != null) {
            nextExpectedSeq = expected + 1
            return exact
        }

        // Missing expected packet: if we have accumulated enough packets ahead, skip the gap
        // rather than stalling playout indefinitely.
        val firstAvailable = queue.firstKey()
        if (firstAvailable > expected) {
            if (queue.size >= targetDepth) {
                packetLossCount += (firstAvailable - expected)
                val next = queue.remove(firstAvailable)
                nextExpectedSeq = firstAvailable + 1
                return next
            } else {
                // Wait briefly for the late packet to arrive
                underrunCount++
                return null
            }
        }

        // Fallback for stale key smaller than expected
        val fallback = queue.pollFirstEntry()?.value
        if (fallback != null) {
            nextExpectedSeq = fallback.sequenceNumber + 1
        }
        return fallback
    }

    @Synchronized
    fun stats(): JitterBufferStats = JitterBufferStats(
        bufferedPackets = queue.size,
        jitterMs = jitterEstimateMs,
        droppedLatePackets = droppedLatePackets,
        overflowDrops = overflowDrops,
        underrunCount = underrunCount,
        packetLossCount = packetLossCount,
        primed = primed
    )
}
