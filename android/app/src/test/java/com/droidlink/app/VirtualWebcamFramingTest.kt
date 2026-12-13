package com.droidlink.app

import com.droidlink.app.system.WebcamFrameCodec
import com.droidlink.app.system.WebcamFramePacket
import com.droidlink.app.system.WebcamResolutionPreset
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.ByteArrayInputStream
import java.io.DataInputStream

class VirtualWebcamFramingTest {

    @Test
    fun `WebcamFrameCodec V2 round-trips H264 keyframe with flags and orientation`() {
        val annexB = byteArrayOf(0x00, 0x00, 0x00, 0x01, 0x65, 0x11, 0x22, 0x33)
        val flags = WebcamFrameCodec.FLAG_KEYFRAME or WebcamFrameCodec.FLAG_FRONT_MIRROR
        val original = WebcamFramePacket(
            kind = WebcamFrameCodec.KIND_H264,
            flags = flags,
            orientationDegrees = 270,
            ptsUs = 123_456_789L,
            payload = annexB
        )

        val wire = WebcamFrameCodec.encodePacketBytes(original, framingVersion = 2)
        assertEquals(WebcamFrameCodec.V2_MAGIC, wire[0])
        assertEquals(17 + annexB.size, wire.size)

        val decoded = WebcamFrameCodec.readPacket(DataInputStream(ByteArrayInputStream(wire)))
        assertEquals(WebcamFrameCodec.KIND_H264, decoded.kind)
        assertEquals(270, decoded.orientationDegrees)
        assertEquals(123_456_789L, decoded.ptsUs)
        assertTrue(decoded.isKeyframe)
        assertTrue(decoded.isMirrored)
        assertFalse(decoded.isCodecConfig)
        assertArrayEquals(annexB, decoded.payload)
    }

    @Test
    fun `WebcamFrameCodec V1 remains backward compatible`() {
        val pcm = byteArrayOf(1, 2, 3, 4, 5, 6)
        val original = WebcamFramePacket(
            kind = WebcamFrameCodec.KIND_PCM16,
            flags = 0,
            orientationDegrees = 0,
            ptsUs = 99_000L,
            payload = pcm
        )

        val wire = WebcamFrameCodec.encodePacketBytes(original, framingVersion = 1)
        assertEquals(13 + pcm.size, wire.size)

        val decoded = WebcamFrameCodec.readPacket(DataInputStream(ByteArrayInputStream(wire)))
        assertEquals(WebcamFrameCodec.KIND_PCM16, decoded.kind)
        assertEquals(99_000L, decoded.ptsUs)
        assertArrayEquals(pcm, decoded.payload)
    }

    @Test
    fun `quantizeOrientation snaps arbitrary sensor angles to 0 90 180 270`() {
        assertEquals(0, WebcamFrameCodec.quantizeOrientation(0))
        assertEquals(0, WebcamFrameCodec.quantizeOrientation(44))
        assertEquals(90, WebcamFrameCodec.quantizeOrientation(45))
        assertEquals(90, WebcamFrameCodec.quantizeOrientation(134))
        assertEquals(180, WebcamFrameCodec.quantizeOrientation(180))
        assertEquals(270, WebcamFrameCodec.quantizeOrientation(260))
        assertEquals(0, WebcamFrameCodec.quantizeOrientation(350))
        assertEquals(0, WebcamFrameCodec.quantizeOrientation(-1))
    }

    @Test
    fun `convertYuv420888ToNv12 tightly packs padded Y plane and interleaved UV plane`() {
        // 4x2 image with padded Y rowStride = 6 and semi-planar UV pixelStride = 2
        val yBytes = byteArrayOf(
            10, 11, 12, 13, 99, 99,
            20, 21, 22, 23, 99, 99
        )
        val uBytes = byteArrayOf(100, 0, 101, 0)
        val vBytes = byteArrayOf(200.toByte(), 0, 201.toByte(), 0)

        val nv12 = WebcamFrameCodec.convertYuv420888ToNv12(
            yBytes = yBytes,
            uBytes = uBytes,
            vBytes = vBytes,
            width = 4,
            height = 2,
            yRowStride = 6,
            uvRowStride = 4,
            uvPixelStride = 2
        )

        val expected = byteArrayOf(
            10, 11, 12, 13,
            20, 21, 22, 23,
            100, 200.toByte(), 101, 201.toByte()
        )
        assertArrayEquals(expected, nv12)
    }

    @Test
    fun `WebcamResolutionPreset parses 720p and 1080p presets`() {
        assertEquals(WebcamResolutionPreset.HD_720P, WebcamResolutionPreset.fromId("720p"))
        assertEquals(WebcamResolutionPreset.FHD_1080P, WebcamResolutionPreset.fromId("1080p"))
        assertEquals(1920, WebcamResolutionPreset.FHD_1080P.width)
        assertEquals(1080, WebcamResolutionPreset.FHD_1080P.height)
    }
}
