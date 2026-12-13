package com.droidlink.app

import com.droidlink.app.protocol.AvStreamStartPayload
import com.droidlink.app.protocol.ChunkedTransferOfferPayload
import com.droidlink.app.protocol.HostProfileSyncPayload
import com.droidlink.app.protocol.MessageTypes
import com.droidlink.app.protocol.ProtocolCodec
import com.droidlink.app.protocol.ProximityHandoffIntentPayload
import com.macconnect.app.protocol.HelloPayload
import com.macconnect.app.protocol.NegotiatedSessionCapabilities
import com.macconnect.app.protocol.ProtocolNegotiator
import com.macconnect.app.protocol.WireProtocol
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ProtocolNegotiationTest {

    @Test
    fun `negotiates v2 with full Phase 1 capability intersection`() {
        val negotiated = ProtocolNegotiator.negotiate(
            localVersion = 2,
            peerVersion = 2,
            localCapabilities = WireProtocol.Capabilities.defaultV2,
            peerCapabilities = listOf(
                WireProtocol.Capabilities.FILES,
                WireProtocol.Capabilities.VIRTUAL_WEBCAM_V2,
                WireProtocol.Capabilities.BLE_PROXIMITY_CHIPKAO_V2,
                WireProtocol.Capabilities.PARALLEL_CHUNKED_TRANSFER_V2,
                WireProtocol.Capabilities.MULTI_HOST_PAIRING_V2,
                "future_experimental_v3"
            )
        )

        assertEquals(2, negotiated.negotiatedVersion)
        assertTrue(negotiated.isV2)
        assertTrue(negotiated.supports(WireProtocol.Capabilities.VIRTUAL_WEBCAM_V2))
        assertTrue(negotiated.supports(WireProtocol.Capabilities.BLE_PROXIMITY_CHIPKAO_V2))
        assertTrue(negotiated.supports(WireProtocol.Capabilities.PARALLEL_CHUNKED_TRANSFER_V2))
        assertTrue(negotiated.supports(WireProtocol.Capabilities.MULTI_HOST_PAIRING_V2))
        assertFalse(negotiated.supports("future_experimental_v3"))
    }

    @Test
    fun `gracefully falls back to v1 and strips v2 capabilities for legacy peers`() {
        val negotiated = ProtocolNegotiator.negotiate(
            localVersion = 2,
            peerVersion = null,
            localCapabilities = WireProtocol.Capabilities.defaultV2,
            peerCapabilities = listOf(
                WireProtocol.Capabilities.FILES,
                WireProtocol.Capabilities.CLIPBOARD_E2EE,
                WireProtocol.Capabilities.VIRTUAL_WEBCAM_V2 // even if advertised, v1 strips *_v2
            )
        )

        assertEquals(1, negotiated.negotiatedVersion)
        assertFalse(negotiated.isV2)
        assertTrue(negotiated.supports(WireProtocol.Capabilities.FILES))
        assertTrue(negotiated.supports(WireProtocol.Capabilities.CLIPBOARD_E2EE))
        assertFalse(negotiated.supports(WireProtocol.Capabilities.VIRTUAL_WEBCAM_V2))
        assertFalse(NegotiatedSessionCapabilities.V1_FALLBACK.isV2)
    }

    @Test
    fun `HelloPayload encodes protocolVersion 2 and capabilities cleanly`() {
        val hello = HelloPayload(
            deviceName = "Pixel 9 Pro",
            platform = "android",
            model = "Pixel 9 Pro",
            osVersion = "15",
            controlPort = 47921,
            transferPort = 47922,
            certFingerprint = "AA".repeat(32),
            capabilities = WireProtocol.Capabilities.defaultV2,
            protocolVersion = WireProtocol.VERSION
        )
        val encoded = WireProtocol.encodeEnvelope(WireProtocol.MessageType.HELLO, "android-1", hello)
        val parsed = WireProtocol.gson.fromJson(encoded, com.google.gson.JsonObject::class.java)
        val payloadObj = parsed.getAsJsonObject("payload")

        assertEquals(2, parsed.get("v").asInt)
        assertEquals(2, payloadObj.get("protocolVersion").asInt)
        assertTrue(payloadObj.getAsJsonArray("capabilities").toString().contains("virtual_webcam_v2"))
    }

    @Test
    fun `ProtocolV2 kotlinx serialization round-trips all Phase 1 typed payloads`() {
        val avEnv = ProtocolCodec.encodeEnvelope(
            type = MessageTypes.AV_STREAM_START,
            deviceId = "mac-home",
            targetDeviceId = "android-1",
            payload = AvStreamStartPayload(
                sessionId = "cam-1",
                video = true,
                audio = false,
                width = 1920,
                height = 1080,
                fps = 30,
                cameraFacing = "front",
                resolutionPreset = "1080p",
                pixelFormat = "h264",
                orientationDegrees = 90
            ),
            serializer = AvStreamStartPayload.serializer()
        )
        val decodedAv = ProtocolCodec.decodeRaw(avEnv)
        val avPayload = ProtocolCodec.decodePayload(decodedAv, AvStreamStartPayload.serializer())
        assertEquals("1080p", avPayload.resolutionPreset)
        assertEquals(90, avPayload.orientationDegrees)
        assertEquals("front", avPayload.cameraFacing)

        val proxEnv = ProtocolCodec.encodeEnvelope(
            type = MessageTypes.PROXIMITY_HANDOFF_INTENT,
            deviceId = "android-1",
            targetDeviceId = "mac-home",
            payload = ProximityHandoffIntentPayload(
                handoffId = "chipkao-42",
                ephemeralTokenHex = "02AABBCC",
                rssiDbm = -47,
                summaryTitle = "QuarterlyDeck.pdf",
                totalBytes = 12_500_000L
            ),
            serializer = ProximityHandoffIntentPayload.serializer()
        )
        val proxPayload = ProtocolCodec.decodePayload(
            ProtocolCodec.decodeRaw(proxEnv),
            ProximityHandoffIntentPayload.serializer()
        )
        assertEquals(-47, proxPayload.rssiDbm)
        assertEquals("QuarterlyDeck.pdf", proxPayload.summaryTitle)

        val chunkEnv = ProtocolCodec.encodeEnvelope(
            type = MessageTypes.CHUNKED_TRANSFER_OFFER,
            deviceId = "android-1",
            targetDeviceId = "mac-home",
            payload = ChunkedTransferOfferPayload(
                transferId = "xfer-99",
                fileName = "4K_Video.mp4",
                mimeType = "video/mp4",
                totalBytes = 128_000_000L,
                chunkSizeBytes = 4 * 1024 * 1024,
                totalChunks = 32,
                parallelStreams = 5,
                fileSha256 = "AB".repeat(32),
                dataPort = 47926
            ),
            serializer = ChunkedTransferOfferPayload.serializer()
        )
        val chunkPayload = ProtocolCodec.decodePayload(
            ProtocolCodec.decodeRaw(chunkEnv),
            ChunkedTransferOfferPayload.serializer()
        )
        assertEquals(5, chunkPayload.parallelStreams)
        assertEquals(32, chunkPayload.totalChunks)

        val hostEnv = ProtocolCodec.encodeEnvelope(
            type = MessageTypes.HOST_PROFILE_SYNC,
            deviceId = "android-1",
            targetDeviceId = "mac-office",
            payload = HostProfileSyncPayload(
                deviceId = "mac-office",
                friendlyLabel = "Office Mac",
                mdnsHostname = "office-mac.local",
                connectionPriority = 10
            ),
            serializer = HostProfileSyncPayload.serializer()
        )
        val hostPayload = ProtocolCodec.decodePayload(
            ProtocolCodec.decodeRaw(hostEnv),
            HostProfileSyncPayload.serializer()
        )
        assertEquals("Office Mac", hostPayload.friendlyLabel)
        assertEquals(10, hostPayload.connectionPriority)
    }
}
