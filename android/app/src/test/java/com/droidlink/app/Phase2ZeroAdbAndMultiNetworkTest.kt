package com.droidlink.app

import com.droidlink.app.mirror.ScreenMirrorService
import com.droidlink.app.network.MultiNetworkTransportManager
import com.droidlink.app.network.ZeroDevTransportMode
import com.droidlink.app.protocol.MirrorConfigPayload
import com.droidlink.app.protocol.MirrorStatusPayload
import com.droidlink.app.protocol.NetworkEndpointDescriptor
import com.droidlink.app.protocol.NetworkEndpointsPayload
import com.droidlink.app.protocol.P2pIceSignalPayload
import com.droidlink.app.protocol.ProtocolCodec
import com.macconnect.app.network.NetworkStateMonitor
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.nio.ByteBuffer
import kotlin.math.abs

class Phase2ZeroAdbAndMultiNetworkTest {

    @Test
    fun wifiQrPayloadEscapesSpecialWpaCharacters() {
        val qr = NetworkStateMonitor.buildWifiQrPayload("DIRECT-Mac;Link:1", "pass\\word;123")
        assertEquals("WIFI:T:WPA;S:DIRECT-Mac\\;Link\\:1;P:pass\\\\word\\;123;;", qr)
    }

    @Test
    fun softLimitPcm16PreservesUnityGainAndPreventsHardClipping() {
        // Sample 0: quiet signal (10000 -> ~0.305 FS, well below 0.85 knee -> unity gain)
        // Sample 1: full-scale hot peak (32767 with 1.5x gain -> smoothly limited below 32767)
        // Sample 2: negative hot peak (-32768 with 1.5x gain -> smoothly limited above -32768)
        val quiet = 10_000
        val posHot = 32_767
        val negHot = -32_768
        val pcm = ByteArray(6)
        writeLe16(pcm, 0, quiet)
        writeLe16(pcm, 2, posHot)
        writeLe16(pcm, 4, negHot)

        ScreenMirrorService.softLimitPcm16InPlace(pcm, length = pcm.size, gain = 1.0f)
        val outQuiet = readLe16(pcm, 0)
        val outPos = readLe16(pcm, 2)
        val outNeg = readLe16(pcm, 4)

        // Quiet signal maintains unity-gain parity (within +/- 1 LSB rounding)
        assertTrue("Expected unity gain parity for quiet signal, got $outQuiet", abs(outQuiet - quiet) <= 1)
        // Hot peaks are smoothly compressed below full-scale ceiling without wrapping/clipping
        assertTrue("Positive peak should be softly limited < 32767, got $outPos", outPos in 28_000..32_500)
        assertTrue("Negative peak should be softly limited > -32768, got $outNeg", outNeg in -32_500..-28_000)
    }

    @Test
    fun tailscaleCgnatClassifierIdentifies10064Slash10Range() {
        assertTrue(MultiNetworkTransportManager.isTailscaleCgnatIp("100.64.0.1"))
        assertTrue(MultiNetworkTransportManager.isTailscaleCgnatIp("100.101.42.9"))
        assertTrue(MultiNetworkTransportManager.isTailscaleCgnatIp("100.127.255.254"))

        assertFalse(MultiNetworkTransportManager.isTailscaleCgnatIp("100.63.255.255"))
        assertFalse(MultiNetworkTransportManager.isTailscaleCgnatIp("100.128.0.1"))
        assertFalse(MultiNetworkTransportManager.isTailscaleCgnatIp("192.168.1.42"))
    }

    @Test
    fun fourModeTransportRankingPrioritizesUsbThenWifiThenVpnThenP2p() {
        val peerEndpoints = listOf(
            NetworkEndpointDescriptor(mode = "p2p_ice", host = "203.0.113.55", port = 51820, priority = 40),
            NetworkEndpointDescriptor(mode = "mesh_vpn", host = "100.90.12.34", port = 47921, priority = 30),
            NetworkEndpointDescriptor(mode = "wifi_lan", host = "192.168.1.20", port = 47921, priority = 20),
            NetworkEndpointDescriptor(mode = "usb_tethering", host = "192.168.42.129", port = 47921, priority = 10)
        )

        val ranked = MultiNetworkTransportManager.rankCandidateHosts(
            peerEndpoints = peerEndpoints,
            fallbackHosts = listOf("127.0.0.1", "192.168.1.20", "192.168.1.99")
        )

        assertEquals(
            listOf("192.168.42.129", "192.168.1.20", "100.90.12.34", "203.0.113.55", "192.168.1.99"),
            ranked
        )
    }

    @Test
    fun interfaceClassifierMapsUsbWifiAndVpnAccurately() {
        assertEquals(
            ZeroDevTransportMode.USB_TETHERING,
            MultiNetworkTransportManager.classifyInterface("rndis0", "192.168.42.129")
        )
        assertEquals(
            ZeroDevTransportMode.WIFI_LAN_OR_HOTSPOT,
            MultiNetworkTransportManager.classifyInterface("wlan0", "192.168.1.50")
        )
        assertEquals(
            ZeroDevTransportMode.MESH_VPN,
            MultiNetworkTransportManager.classifyInterface("tun0", "100.88.5.4")
        )
    }

    @Test
    fun stunBindingRequestAndXorMappedResponseRoundTrip() {
        val txId = byteArrayOf(1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12)
        val req = MultiNetworkTransportManager.buildStunBindingRequest(txId)
        assertEquals(20, req.size)
        assertEquals(0x00, req[0].toInt() and 0xFF)
        assertEquals(0x01, req[1].toInt() and 0xFF)

        // Construct valid RFC 5389 Binding Success response with XOR-MAPPED-ADDRESS for 203.0.113.42:54321
        val cookie = 0x2112A442
        val targetPort = 54321
        val xPort = targetPort xor ((cookie ushr 16) and 0xFFFF)
        val resp = ByteBuffer.allocate(32).apply {
            putShort(0x0101) // Binding Success
            putShort(12)     // Attribute length (4 header + 8 value)
            putInt(cookie)
            put(txId)
            putShort(0x0020) // XOR-MAPPED-ADDRESS
            putShort(8)
            put(0)
            put(1)           // IPv4 family
            putShort(xPort.toShort())
            put((203 xor ((cookie ushr 24) and 0xFF)).toByte())
            put((0 xor ((cookie ushr 16) and 0xFF)).toByte())
            put((113 xor ((cookie ushr 8) and 0xFF)).toByte())
            put((42 xor (cookie and 0xFF)).toByte())
        }.array()

        val parsed = MultiNetworkTransportManager.parseStunBindingResponse(resp, resp.size, txId)
        assertNotNull(parsed)
        assertEquals("203.0.113.42", parsed?.first)
        assertEquals(54321, parsed?.second)
    }

    @Test
    fun protocolV2Phase2PayloadsSerializeAndDeserializeCleanly() {
        val mirrorCfg = MirrorConfigPayload(
            bitrateBps = 16_000_000,
            fps = 120,
            requestKeyFrame = true,
            includeAudio = true,
            scaleMode = "fill",
            rotationOverrideDeg = 90
        )
        val encodedCfg = ProtocolCodec.json.encodeToString(MirrorConfigPayload.serializer(), mirrorCfg)
        assertEquals(mirrorCfg, ProtocolCodec.json.decodeFromString(MirrorConfigPayload.serializer(), encodedCfg))

        val status = MirrorStatusPayload(
            active = true,
            width = 1080,
            height = 2400,
            fps = 119.5,
            accessibilityReady = true,
            audioActive = true,
            targetFps = 120,
            bitrateBps = 16_000_000
        )
        val encodedStatus = ProtocolCodec.json.encodeToString(MirrorStatusPayload.serializer(), status)
        assertEquals(status, ProtocolCodec.json.decodeFromString(MirrorStatusPayload.serializer(), encodedStatus))

        val endpoints = NetworkEndpointsPayload(
            endpoints = listOf(NetworkEndpointDescriptor(mode = "usb_tethering", host = "192.168.42.129", priority = 10)),
            activeMode = "usb_tethering",
            stunReflexiveIp = "198.51.100.7",
            stunReflexivePort = 44123
        )
        val encodedEndpoints = ProtocolCodec.json.encodeToString(NetworkEndpointsPayload.serializer(), endpoints)
        assertEquals(endpoints, ProtocolCodec.json.decodeFromString(NetworkEndpointsPayload.serializer(), encodedEndpoints))

        val ice = P2pIceSignalPayload(
            sessionId = "sess-1",
            kind = "candidate",
            candidateIp = "198.51.100.7",
            candidatePort = 44123,
            ufrag = "abcd1234"
        )
        val encodedIce = ProtocolCodec.json.encodeToString(P2pIceSignalPayload.serializer(), ice)
        assertEquals(ice, ProtocolCodec.json.decodeFromString(P2pIceSignalPayload.serializer(), encodedIce))
    }

    private fun writeLe16(buf: ByteArray, offset: Int, value: Int) {
        buf[offset] = (value and 0xFF).toByte()
        buf[offset + 1] = ((value ushr 8) and 0xFF).toByte()
    }

    private fun readLe16(buf: ByteArray, offset: Int): Int {
        val lo = buf[offset].toInt() and 0xFF
        val hi = buf[offset + 1].toInt()
        return (hi shl 8) or lo
    }
}
