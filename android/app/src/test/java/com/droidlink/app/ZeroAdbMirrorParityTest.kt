package com.droidlink.app

import com.droidlink.app.mirror.ScreenMirrorService
import com.droidlink.app.protocol.DroidLinkPorts
import com.droidlink.app.protocol.MirrorStartPayload
import com.droidlink.app.protocol.ProtocolCodec
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import java.nio.ByteBuffer

class ZeroAdbMirrorParityTest {

    @Test
    fun `DLM3 video frame header encodes exact 24-byte big-endian layout matching macOS`() {
        val header = ScreenMirrorService.encodeVideoFrameHeader(
            width = 1080,
            height = 2400,
            rotationDegrees = 90,
            isConfig = false,
            isKeyFrame = true,
            targetFps = 120,
            ptsUs = 123_456_789L,
            payloadLength = 4096
        )
        assertEquals(24, header.size)

        val buf = ByteBuffer.wrap(header)
        assertEquals(ScreenMirrorService.FRAME_MAGIC_DLM3, buf.int)
        assertEquals(1080, buf.short.toInt() and 0xFFFF)
        assertEquals(2400, buf.short.toInt() and 0xFFFF)
        assertEquals(1, buf.get().toInt() and 0x03) // 90 deg -> rotCode 1
        assertEquals(2, buf.get().toInt() and 0xFF) // keyframe bit = 2
        assertEquals(120, buf.short.toInt() and 0xFFFF)
        assertEquals(123_456_789L, buf.long)
        assertEquals(4096, buf.int)
    }

    @Test
    fun `DLA3 audio frame header encodes exact 24-byte big-endian 48kHz stereo PCM layout`() {
        val header = ScreenMirrorService.encodeAudioFrameHeader(
            sampleRate = 48_000,
            channels = 2,
            flags = ScreenMirrorService.AUDIO_FLAG_PCM16_LE,
            ptsUs = 987_654_321L,
            payloadLength = ScreenMirrorService.AUDIO_FRAME_BYTES
        )
        assertEquals(24, header.size)

        val buf = ByteBuffer.wrap(header)
        assertEquals(ScreenMirrorService.FRAME_MAGIC_DLA3, buf.int)
        assertEquals(48_000, buf.int)
        assertEquals(2, buf.short.toInt() and 0xFFFF)
        assertEquals(ScreenMirrorService.AUDIO_FLAG_PCM16_LE, buf.short.toInt() and 0xFFFF)
        assertEquals(987_654_321L, buf.long)
        assertEquals(1_920, buf.int)
    }

    @Test
    fun `MirrorStartPayload round-trips optional targetHost and decodes legacy JSON without it`() {
        val withHost = MirrorStartPayload(
            streamPort = DroidLinkPorts.MIRROR_STREAM_PORT,
            maxWidth = 1080,
            maxHeight = 2400,
            fps = 60,
            bitrateBps = 8_000_000,
            includeAudio = true,
            targetHost = "192.168.1.42"
        )
        val encoded = ProtocolCodec.json.encodeToString(MirrorStartPayload.serializer(), withHost)
        val decoded = ProtocolCodec.json.decodeFromString(MirrorStartPayload.serializer(), encoded)
        assertEquals(withHost, decoded)

        // Legacy payload without targetHost must decode cleanly with targetHost == null
        val legacyJson = """{"streamPort":47925,"maxWidth":1080,"maxHeight":2400,"fps":60,"bitrateBps":8000000,"includeAudio":false}"""
        val legacy = ProtocolCodec.json.decodeFromString(MirrorStartPayload.serializer(), legacyJson)
        assertEquals(47925, legacy.streamPort)
        assertNull(legacy.targetHost)
    }
}
