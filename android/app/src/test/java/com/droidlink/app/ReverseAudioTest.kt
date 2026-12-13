package com.droidlink.app

import com.droidlink.app.audio.AudioJitterBuffer
import com.droidlink.app.audio.ReverseAudioCodec
import com.droidlink.app.audio.ReverseAudioPacket
import com.droidlink.app.audio.ReverseAudioPacketCodec
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ReverseAudioTest {

    @Test
    fun `audio packet codec round-trips PCM16 and Opus frames with flags and metadata`() {
        val pcmPayload = ByteArray(1920) { (it * 7).toByte() }
        val pcmPacket = ReverseAudioPacket(
            codec = ReverseAudioCodec.PCM16,
            sequenceNumber = 42,
            ptsUs = 987_654_321L,
            sampleRateHz = 48_000,
            channels = 2,
            flags = ReverseAudioPacketCodec.FLAG_RESET,
            payload = pcmPayload
        )
        val pcmBytes = ReverseAudioPacketCodec.encode(pcmPacket)
        assertEquals(ReverseAudioPacketCodec.HEADER_SIZE_BYTES + pcmPayload.size, pcmBytes.size)
        assertEquals(pcmPacket, ReverseAudioPacketCodec.decode(pcmBytes))

        val opusPayload = ByteArray(128) { (0xA0 xor it).toByte() }
        val opusPacket = ReverseAudioPacket(
            codec = ReverseAudioCodec.OPUS,
            sequenceNumber = 43,
            ptsUs = 987_664_321L,
            sampleRateHz = 48_000,
            channels = 2,
            flags = ReverseAudioPacketCodec.FLAG_SILENCE,
            payload = opusPayload
        )
        val opusBytes = ReverseAudioPacketCodec.encode(opusPacket)
        assertEquals(opusPacket, ReverseAudioPacketCodec.decode(opusBytes))
    }

    @Test
    fun `audio packet codec rejects bad magic, invalid channels or rate, and truncated buffers`() {
        val valid = ReverseAudioPacketCodec.encode(
            ReverseAudioPacket(
                codec = ReverseAudioCodec.OPUS,
                sequenceNumber = 1,
                ptsUs = 10_000L,
                sampleRateHz = 48_000,
                channels = 2,
                payload = byteArrayOf(1, 2, 3, 4)
            )
        )

        // Too short
        assertNull(ReverseAudioPacketCodec.decode(valid.copyOf(10)))
        // Truncated payload (claims 4 bytes, only 2 present)
        assertNull(ReverseAudioPacketCodec.decode(valid, length = valid.size - 2))
        // Bad magic
        assertNull(ReverseAudioPacketCodec.decode(valid.copyOf().apply { this[0] = 0x00 }))
        // Invalid codec byte
        assertNull(ReverseAudioPacketCodec.decode(valid.copyOf().apply { this[1] = 0x09 }))
        // Invalid channels (0 or 3)
        assertNull(ReverseAudioPacketCodec.decode(valid.copyOf().apply { this[16] = 0 }))
        assertNull(ReverseAudioPacketCodec.decode(valid.copyOf().apply { this[16] = 3 }))
        // Out-of-bounds sample rate (scaled < 80 -> < 8000 Hz)
        assertNull(ReverseAudioPacketCodec.decode(valid.copyOf().apply {
            this[14] = 0
            this[15] = 10
        }))
    }

    @Test
    fun `jitter buffer primes to target depth, reorders out-of-order packets, drops late frames, and caps overflow`() {
        val buffer = AudioJitterBuffer(targetDepthPackets = 3, maxDepthPackets = 5)

        fun pkt(seq: Int, flags: Int = 0) = ReverseAudioPacket(
            codec = ReverseAudioCodec.OPUS,
            sequenceNumber = seq,
            ptsUs = seq * 10_000L,
            sampleRateHz = 48_000,
            channels = 2,
            flags = flags,
            payload = byteArrayOf(seq.toByte())
        )

        // Push 2 packets out of order -> not yet primed (targetDepth = 3)
        assertTrue(buffer.push(pkt(2), arrivalTimeMs = 1_000L))
        assertNull(buffer.pop())
        assertTrue(buffer.push(pkt(0), arrivalTimeMs = 1_025L))
        assertNull(buffer.pop())

        // 3rd packet primes the buffer and yields strictly ordered 0, 1, 2
        assertTrue(buffer.push(pkt(1), arrivalTimeMs = 1_030L))
        assertEquals(0, buffer.pop()?.sequenceNumber)
        assertEquals(1, buffer.pop()?.sequenceNumber)
        assertEquals(2, buffer.pop()?.sequenceNumber)
        assertTrue("Expected positive RFC 3550 jitter estimate on irregular arrivals", buffer.stats().jitterMs > 0.0)

        // Late packet (seq 1 after seq 2 played) must be dropped and counted
        assertFalse(buffer.push(pkt(1), arrivalTimeMs = 1_040L))
        assertEquals(1, buffer.stats().droppedLatePackets)

        // Pop on empty increments underrun count and clears primed state
        assertNull(buffer.pop())
        assertEquals(1, buffer.stats().underrunCount)
        assertFalse(buffer.stats().primed)

        // Overflow protection: pushing 8 packets into maxDepth=5 drops 3 oldest
        for (seq in 10..17) {
            assertTrue(buffer.push(pkt(seq), arrivalTimeMs = 2_000L + seq * 10L))
        }
        val overflowStats = buffer.stats()
        assertEquals(5, overflowStats.bufferedPackets)
        assertEquals(3, overflowStats.overflowDrops)

        // Packet loss gap skip: reset with FLAG_RESET at seq 100, skip 101, push 102, 103, 104
        assertTrue(buffer.push(pkt(100, flags = ReverseAudioPacketCodec.FLAG_RESET), arrivalTimeMs = 3_000L))
        assertTrue(buffer.push(pkt(102), arrivalTimeMs = 3_020L))
        assertTrue(buffer.push(pkt(103), arrivalTimeMs = 3_030L))
        assertTrue(buffer.push(pkt(104), arrivalTimeMs = 3_040L))
        assertEquals(100, buffer.pop()?.sequenceNumber)
        val afterGap = buffer.pop()
        assertNotNull(afterGap)
        assertEquals(102, afterGap!!.sequenceNumber)
        assertEquals(1, buffer.stats().packetLossCount)
    }
}
