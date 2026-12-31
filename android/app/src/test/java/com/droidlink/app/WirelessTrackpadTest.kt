package com.droidlink.app

import com.droidlink.app.input.MacKeyCodes
import com.droidlink.app.input.MacKeyModifiers
import com.droidlink.app.input.MacMediaKeys
import com.droidlink.app.input.PointerAccelerationCurve
import com.droidlink.app.input.TrackpadBinaryCodec
import com.droidlink.app.input.TrackpadGestureInterpreter
import com.droidlink.app.input.TrackpadPacket
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.abs

class WirelessTrackpadTest {

    @Test
    fun `binary codec round-trips every trackpad and keyboard opcode losslessly`() {
        val packets = listOf(
            TrackpadPacket.Move(seq = 1, dx = 12.5f, dy = -7.25f, flags = 3),
            TrackpadPacket.LeftClick(seq = 2, clickCount = 2),
            TrackpadPacket.RightClick(seq = 3, clickCount = 1),
            TrackpadPacket.LeftDown(seq = 4),
            TrackpadPacket.LeftUp(seq = 5),
            TrackpadPacket.Scroll(seq = 6, dx = -3.5f, dy = 18.0f, phase = 2),
            TrackpadPacket.PinchZoom(seq = 7, scaleDelta = 0.24f),
            TrackpadPacket.KeyEvent(
                seq = 8,
                macKeyCode = MacKeyCodes.KEY_C,
                modifiersMask = MacKeyModifiers.COMMAND or MacKeyModifiers.SHIFT,
                isDown = true
            ),
            TrackpadPacket.UnicodeText(seq = 9, text = "Hello DroidLink v2.5.0 🚀"),
            TrackpadPacket.MediaKey(seq = 10, nxKeyType = MacMediaKeys.PLAY_PAUSE),
            TrackpadPacket.HeartbeatPing(seq = 11, timestampMs = 1_750_000_123_456L),
            TrackpadPacket.HeartbeatPong(seq = 12, echoTimestampMs = 1_750_000_123_456L)
        )

        for (original in packets) {
            val encoded = TrackpadBinaryCodec.encode(original)
            assertEquals(TrackpadBinaryCodec.MAGIC, encoded[0])
            val decoded = TrackpadBinaryCodec.decode(encoded)
            assertEquals("Round-trip mismatch for $original", original, decoded)
        }
    }

    @Test
    fun `binary codec rejects malformed, truncated, non-finite, and oversized packets`() {
        // Empty and too short
        assertNull(TrackpadBinaryCodec.decode(ByteArray(0)))
        assertNull(TrackpadBinaryCodec.decode(byteArrayOf(TrackpadBinaryCodec.MAGIC, 0x01, 0, 0)))

        // Wrong magic byte
        val validMove = TrackpadBinaryCodec.encode(TrackpadPacket.Move(seq = 1, dx = 1f, dy = 2f))
        val badMagic = validMove.copyOf().apply { this[0] = 0x55 }
        assertNull(TrackpadBinaryCodec.decode(badMagic))

        // Truncated move packet
        assertNull(TrackpadBinaryCodec.decode(validMove.copyOf(10)))

        // Non-finite NaN / Infinity float payload rejected
        val nanMove = TrackpadBinaryCodec.encode(TrackpadPacket.Move(seq = 2, dx = Float.NaN, dy = 1f))
        assertNull(TrackpadBinaryCodec.decode(nanMove))
        val infPinch = TrackpadBinaryCodec.encode(TrackpadPacket.PinchZoom(seq = 3, scaleDelta = Float.POSITIVE_INFINITY))
        assertNull(TrackpadBinaryCodec.decode(infPinch))

        // Oversized unicode text gets safely capped at MAX_UNICODE_BYTES on encode and decodes cleanly
        val hugeText = "A".repeat(TrackpadBinaryCodec.MAX_UNICODE_BYTES + 200)
        val encodedHuge = TrackpadBinaryCodec.encode(TrackpadPacket.UnicodeText(seq = 4, text = hugeText))
        val decodedHuge = TrackpadBinaryCodec.decode(encodedHuge) as? TrackpadPacket.UnicodeText
        assertNotNull(decodedHuge)
        assertEquals(TrackpadBinaryCodec.MAX_UNICODE_BYTES, decodedHuge!!.text.toByteArray(Charsets.UTF_8).size)

        // Unknown opcode rejected
        val unknownOp = validMove.copyOf().apply { this[1] = 0x7F }
        assertNull(TrackpadBinaryCodec.decode(unknownOp))
    }

    @Test
    fun `pointer acceleration curve boosts fast flicks more than micro-movements and scales with sensitivity`() {
        val curve = PointerAccelerationCurve(sensitivity = 1.0f)

        // Zero delta produces zero
        val (zeroX, zeroY) = curve.transform(0f, 0f, 16L)
        assertEquals(0f, zeroX, 0.0001f)
        assertEquals(0f, zeroY, 0.0001f)

        // Slow precision movement (1 dp in 16ms -> velocity 0.0625 dp/ms -> precision gain 0.75x)
        val (slowX, _) = curve.transform(1.0f, 0f, 16L)
        val slowGain = slowX / 1.0f
        assertEquals(0.75f, slowGain, 0.01f)

        // Fast flick (24 dp in 10ms -> velocity 2.4 dp/ms -> significantly higher gain)
        val (fastX, _) = curve.transform(24.0f, 0f, 10L)
        val fastGain = fastX / 24.0f
        assertTrue("Expected fast flick gain ($fastGain) > slow gain ($slowGain)", fastGain > slowGain * 3.0f)

        // Increasing sensitivity scales output proportionally
        val highSens = PointerAccelerationCurve(sensitivity = 2.0f)
        val (doubleSlowX, _) = highSens.transform(1.0f, 0f, 16L)
        assertEquals(slowX * 2.0f, doubleSlowX, 0.01f)
    }

    @Test
    fun `gesture interpreter handles single tap, two-finger right-click, double-tap drag, pinch, and scroll direction`() {
        val interpreter = TrackpadGestureInterpreter(naturalScroll = true)

        // 1. Single-finger tap -> LeftClick(1)
        assertTrue(interpreter.onGestureStart(1, nowMs = 1_000L).isEmpty())
        val tapEnd = interpreter.onGestureEnd(nowMs = 1_100L)
        assertEquals(listOf(TrackpadGestureInterpreter.GestureAction.LeftClick(1)), tapEnd)

        // 2. Quick second touch within double-tap window -> DragStart, Move, DragEnd
        val dragStart = interpreter.onGestureStart(1, nowMs = 1_220L)
        assertEquals(listOf(TrackpadGestureInterpreter.GestureAction.DragStart), dragStart)
        val dragMove = interpreter.onSingleFingerMove(15f, -5f, nowMs = 1_260L)
        assertEquals(1, dragMove.size)
        assertTrue(dragMove[0] is TrackpadGestureInterpreter.GestureAction.Move)
        val dragEnd = interpreter.onGestureEnd(nowMs = 1_550L)
        assertEquals(listOf(TrackpadGestureInterpreter.GestureAction.DragEnd), dragEnd)

        // 3. Two-finger tap -> RightClick
        assertTrue(interpreter.onGestureStart(2, nowMs = 2_000L).isEmpty())
        val rightTapEnd = interpreter.onGestureEnd(nowMs = 2_120L)
        assertEquals(listOf(TrackpadGestureInterpreter.GestureAction.RightClick), rightTapEnd)

        // 4. Two-finger scroll & pinch with natural vs classic scroll direction
        assertTrue(interpreter.onGestureStart(2, nowMs = 3_000L).isEmpty())
        val naturalActions = interpreter.onTwoFingerTransform(panDxDp = 0f, panDyDp = 10f, zoomFactor = 1.12f, nowMs = 3_020L)
        val pinch = naturalActions.filterIsInstance<TrackpadGestureInterpreter.GestureAction.Pinch>().firstOrNull()
        val naturalScroll = naturalActions.filterIsInstance<TrackpadGestureInterpreter.GestureAction.Scroll>().firstOrNull()
        assertNotNull(pinch)
        assertNotNull(naturalScroll)
        assertEquals(0.12f, pinch!!.scaleDelta, 0.001f)
        assertTrue(naturalScroll!!.dy > 0f)

        interpreter.naturalScroll = false
        val classicActions = interpreter.onTwoFingerTransform(panDxDp = 0f, panDyDp = 10f, zoomFactor = 1.0f, nowMs = 3_040L)
        val classicScroll = classicActions.filterIsInstance<TrackpadGestureInterpreter.GestureAction.Scroll>().firstOrNull()
        assertNotNull(classicScroll)
        assertTrue(classicScroll!!.dy < 0f)
        assertEquals(abs(naturalScroll.dy), abs(classicScroll.dy), 0.001f)
    }

    @Test
    fun `client falls back to WebSocket envelopes until UDP pong verifies reachability and surfaces accessibility status`() =
        kotlinx.coroutines.runBlocking {
            val sentFrames = java.util.concurrent.CopyOnWriteArrayList<Pair<String, String>>()
            val router = object : com.droidlink.app.protocol.DroidLinkTransportRouter {
                override val localDeviceId: String = "android-trackpad-test"
                override suspend fun <T> send(
                    type: String,
                    payload: T,
                    serializer: kotlinx.serialization.KSerializer<T>,
                    targetDeviceId: String?
                ) {
                    sentFrames.add(type to com.droidlink.app.protocol.ProtocolCodec.json.encodeToString(serializer, payload))
                }
            }

            // Use a non-loopback address that has no UDP responder -> must route packets via WebSocket fallback!
            val client = com.droidlink.app.input.WirelessTrackpadClient(
                router = router,
                macHostProvider = { "127.0.0.1" },
                heartbeatIntervalMs = 5_000L
            )
            try {
                client.startSession()
                client.sendLeftClick(count = 1)
                client.sendUnicodeText("Hi")

                val deadline = System.currentTimeMillis() + 3_000L
                var decodedPackets: List<TrackpadPacket> = emptyList()
                while (System.currentTimeMillis() < deadline) {
                    decodedPackets = sentFrames
                        .filter { it.first == com.droidlink.app.protocol.MessageTypes.TRACKPAD_PACKET }
                        .mapNotNull {
                            runCatching {
                                val payload = com.droidlink.app.protocol.ProtocolCodec.json.decodeFromString(
                                    com.droidlink.app.protocol.TrackpadPacketFallbackPayload.serializer(),
                                    it.second
                                )
                                TrackpadBinaryCodec.decode(java.util.Base64.getDecoder().decode(payload.binaryBase64))
                            }.getOrNull()
                        }
                    if (decodedPackets.any { it is TrackpadPacket.LeftClick } &&
                        decodedPackets.any { it is TrackpadPacket.UnicodeText && it.text == "Hi" }
                    ) {
                        break
                    }
                    kotlinx.coroutines.delay(25L)
                }

                assertTrue(
                    "Expected LeftClick packet over WebSocket fallback, got $decodedPackets",
                    decodedPackets.any { it is TrackpadPacket.LeftClick }
                )
                assertTrue(
                    "Expected UnicodeText packet over WebSocket fallback, got $decodedPackets",
                    decodedPackets.any { it is TrackpadPacket.UnicodeText && it.text == "Hi" }
                )

                // Accessibility denied status from Mac must update uiState cleanly.
                val statusJson = com.droidlink.app.protocol.ProtocolCodec.encodeEnvelope(
                    deviceId = "mac-host",
                    type = com.droidlink.app.protocol.MessageTypes.TRACKPAD_STATUS,
                    payload = com.droidlink.app.protocol.TrackpadStatusPayload(
                        active = false,
                        accessibilityGranted = false,
                        udpPort = 47928,
                        guidanceMessage = "Grant Accessibility permission in System Settings"
                    ),
                    serializer = com.droidlink.app.protocol.TrackpadStatusPayload.serializer()
                )
                val env = com.droidlink.app.protocol.ProtocolCodec.decodeRaw(statusJson)
                client.handle(env)

                assertEquals(false, client.uiState.value.accessibilityGranted)
                assertEquals("Grant Accessibility permission in System Settings", client.uiState.value.accessibilityGuidance)
            } finally {
                client.stopSession(notifyMac = false)
            }
        }
}
