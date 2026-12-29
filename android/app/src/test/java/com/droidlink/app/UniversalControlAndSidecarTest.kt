// Built with DroidLink by Vaibhav Tripathi.
package com.droidlink.app

import androidx.test.core.app.ApplicationProvider
import com.droidlink.app.display.SidecarFrameCodec
import com.droidlink.app.display.SidecarFrameHeader
import com.droidlink.app.display.SidecarTouchMapper
import com.droidlink.app.input.UniversalControlCoordinateMapper
import com.droidlink.app.input.UniversalControlInputSink
import com.droidlink.app.input.UniversalControlReceiver
import com.droidlink.app.protocol.DroidLinkPorts
import com.droidlink.app.protocol.DroidLinkTransportRouter
import com.droidlink.app.protocol.ExtDisplayConfigPayload
import com.droidlink.app.protocol.ExtDisplayTouchPayload
import com.droidlink.app.protocol.MessageTypes
import com.droidlink.app.protocol.ProtocolCodec
import com.droidlink.app.protocol.RawWireEnvelope
import com.droidlink.app.protocol.UcEdgeEnterPayload
import com.droidlink.app.protocol.UcEdgeExitPayload
import com.droidlink.app.protocol.UcInputPayload
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.KSerializer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.ConscryptMode

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], application = android.app.Application::class)
@ConscryptMode(ConscryptMode.Mode.OFF)
class UniversalControlAndSidecarTest {

    private class RecordingRouter : DroidLinkTransportRouter {
        override val localDeviceId: String = "android-batch6a-test"
        val sentFrames = mutableListOf<Pair<String, String>>()

        override suspend fun <T> send(
            type: String,
            payload: T,
            serializer: KSerializer<T>,
            targetDeviceId: String?
        ) {
            val encoded = ProtocolCodec.encodeEnvelope(
                type = type,
                deviceId = localDeviceId,
                targetDeviceId = targetDeviceId,
                payload = payload,
                serializer = serializer
            )
            sentFrames.add(type to encoded)
        }
    }

    private class FakeUniversalControlSink : UniversalControlInputSink {
        var cursorVisible = false
        var lastX = -1f
        var lastY = -1f
        var lastDragging = false
        var tapCount = 0
        var dragCount = 0
        var scrollCount = 0
        val globalActions = mutableListOf<String>()
        val injectedKeys = mutableListOf<Triple<Int?, Long, String?>>()

        override fun showCursor(x: Float, y: Float, dragging: Boolean): Boolean {
            cursorVisible = true
            lastX = x
            lastY = y
            lastDragging = dragging
            return true
        }

        override fun updateCursor(x: Float, y: Float, dragging: Boolean): Boolean {
            lastX = x
            lastY = y
            lastDragging = dragging
            return true
        }

        override fun hideCursor() {
            cursorVisible = false
            lastDragging = false
        }

        override fun tap(x: Float, y: Float, durationMs: Long): Boolean {
            tapCount++
            return true
        }

        override fun drag(startX: Float, startY: Float, endX: Float, endY: Float, durationMs: Long): Boolean {
            dragCount++
            return true
        }

        override fun scroll(x: Float, y: Float, dx: Float, dy: Float): Boolean {
            scrollCount++
            return true
        }

        override fun globalAction(actionName: String): Boolean {
            globalActions.add(actionName)
            return true
        }

        override fun injectKey(keyCode: Int?, modifiersMask: Long, text: String?): Boolean {
            injectedKeys.add(Triple(keyCode, modifiersMask, text))
            return true
        }
    }

    private fun <T> makeEnvelope(type: String, payload: T, serializer: KSerializer<T>): RawWireEnvelope {
        val raw = ProtocolCodec.encodeEnvelope(
            type = type,
            deviceId = "mac-host-1",
            targetDeviceId = "android-batch6a-test",
            payload = payload,
            serializer = serializer
        )
        return ProtocolCodec.json.decodeFromString(RawWireEnvelope.serializer(), raw)
    }

    @Test
    fun universalControl_edgeEnterClampMoveTapDragAndReturnEdgeExit() = runBlocking {
        val context = ApplicationProvider.getApplicationContext<android.app.Application>()
        val router = RecordingRouter()
        val sink = FakeUniversalControlSink()
        var clipboardSyncTriggered = false

        val receiver = UniversalControlReceiver(
            context = context,
            router = router,
            inputSink = sink,
            screenBoundsProvider = { 1080 to 2400 },
            onCrossEdgeClipboardSync = { clipboardSyncTriggered = true }
        )

        // Mac right edge -> enters Android left edge at y = 50%
        receiver.handle(
            makeEnvelope(
                MessageTypes.UC_EDGE_ENTER,
                UcEdgeEnterPayload(
                    sessionId = "uc-sess-1",
                    edge = "right",
                    normPosition = 0.5,
                    sourcePlatform = "macos",
                    targetDeviceId = "android-batch6a-test",
                    cursorSpeedScale = 1.0
                ),
                UcEdgeEnterPayload.serializer()
            )
        )

        assertTrue(receiver.state.value.active)
        assertTrue(sink.cursorVisible)
        assertTrue(clipboardSyncTriggered)
        assertEquals(6f, sink.lastX, 0.5f)
        assertEquals(1199.5f, sink.lastY, 1.0f)

        // Move far right & down beyond bounds -> must clamp cleanly within [0..1079] x [0..2399]
        receiver.handle(
            makeEnvelope(
                MessageTypes.UC_INPUT,
                UcInputPayload(sessionId = "uc-sess-1", seq = 1, eventKind = "move", dx = 5000.0, dy = 5000.0),
                UcInputPayload.serializer()
            )
        )
        assertEquals(1079f, receiver.state.value.cursorX, 0.01f)
        assertEquals(2399f, receiver.state.value.cursorY, 0.01f)

        // Click -> dispatches tap
        receiver.handle(
            makeEnvelope(
                MessageTypes.UC_INPUT,
                UcInputPayload(sessionId = "uc-sess-1", seq = 2, eventKind = "mouse_down", button = 0),
                UcInputPayload.serializer()
            )
        )
        receiver.handle(
            makeEnvelope(
                MessageTypes.UC_INPUT,
                UcInputPayload(sessionId = "uc-sess-1", seq = 3, eventKind = "mouse_up", button = 0),
                UcInputPayload.serializer()
            )
        )
        assertEquals(1, sink.tapCount)

        // Push back across left return edge -> exits session & notifies Mac with uc_edge_exit
        receiver.handle(
            makeEnvelope(
                MessageTypes.UC_INPUT,
                UcInputPayload(sessionId = "uc-sess-1", seq = 4, eventKind = "move", dx = -1200.0, dy = 0.0),
                UcInputPayload.serializer()
            )
        )
        assertFalse(receiver.state.value.active)
        assertFalse(sink.cursorVisible)
        assertTrue(router.sentFrames.any { it.first == MessageTypes.UC_EDGE_EXIT })
    }

    @Test
    fun universalControl_escapeHotkeyResetsOverlayAndSession() = runBlocking {
        val context = ApplicationProvider.getApplicationContext<android.app.Application>()
        val router = RecordingRouter()
        val sink = FakeUniversalControlSink()

        val receiver = UniversalControlReceiver(
            context = context,
            router = router,
            inputSink = sink,
            screenBoundsProvider = { 1080 to 2400 }
        )

        receiver.handle(
            makeEnvelope(
                MessageTypes.UC_EDGE_ENTER,
                UcEdgeEnterPayload(
                    sessionId = "uc-esc-1",
                    edge = "left",
                    normPosition = 0.25,
                    sourcePlatform = "macos",
                    targetDeviceId = "android-batch6a-test"
                ),
                UcEdgeEnterPayload.serializer()
            )
        )
        assertTrue(receiver.state.value.active)
        assertTrue(sink.cursorVisible)

        // Ctrl + Option + Esc (keyCode 53, modifiersMask = Control | Option)
        val escMask = UniversalControlCoordinateMapper.MODIFIER_CONTROL or UniversalControlCoordinateMapper.MODIFIER_OPTION
        receiver.handle(
            makeEnvelope(
                MessageTypes.UC_INPUT,
                UcInputPayload(
                    sessionId = "uc-esc-1",
                    seq = 10,
                    eventKind = "key_down",
                    keyCode = UniversalControlCoordinateMapper.ESCAPE_VIRTUAL_KEYCODE,
                    modifiersMask = escMask
                ),
                UcInputPayload.serializer()
            )
        )

        assertFalse(receiver.state.value.active)
        assertFalse(sink.cursorVisible)
        assertEquals("escape_hotkey", receiver.state.value.lastReason)
        assertTrue(router.sentFrames.any { it.first == MessageTypes.UC_EDGE_EXIT })
    }

    @Test
    fun sidecarFrameCodec_dle3RoundTripAndValidation() {
        val header = SidecarFrameHeader(
            width = 2560,
            height = 1600,
            codec = SidecarFrameCodec.CODEC_HEVC,
            flags = SidecarFrameCodec.FLAG_CODEC_CONFIG or SidecarFrameCodec.FLAG_KEYFRAME,
            fps = 120,
            ptsUs = 42_123_456L,
            payloadLength = 32_768
        )
        val encoded = SidecarFrameCodec.encode(header)
        assertEquals(SidecarFrameCodec.HEADER_BYTES, encoded.size)

        val decoded = SidecarFrameCodec.decode(encoded)
        assertNotNull(decoded)
        assertEquals(header, decoded)
        assertTrue(decoded!!.isHevc)
        assertTrue(decoded.isCodecConfig)
        assertTrue(decoded.isKeyframe)

        // Bad magic rejected
        val corrupt = encoded.copyOf()
        corrupt[0] = 0x00
        assertNull(SidecarFrameCodec.decode(corrupt))
    }

    @Test
    fun sidecarTouchMapper_stylusPressureTiltAndConfigNegotiationSerialization() {
        // S-Pen stylus sample tilted 45 deg at +90 deg orientation (pointing right)
        val stylusTouch = SidecarTouchMapper.mapSample(
            sessionId = "sidecar-1",
            action = "move",
            pointerId = 0,
            x = 1280f,
            y = 800f,
            surfaceWidth = 2560,
            surfaceHeight = 1600,
            pressure = 0.78f,
            tiltRadians = (Math.PI / 4.0).toFloat(),
            orientationRadians = (Math.PI / 2.0).toFloat(),
            isStylus = true
        )
        assertEquals("stylus", stylusTouch.toolType)
        assertEquals(0.5, stylusTouch.normX, 0.001)
        assertEquals(0.5, stylusTouch.normY, 0.001)
        assertEquals(0.78, stylusTouch.pressure, 0.01)
        assertTrue(stylusTouch.tiltX > 0.65 && stylusTouch.tiltX <= 1.0)
        assertEquals(0.0, stylusTouch.tiltY, 0.01)

        // Out-of-bounds coordinates & pressure clamp cleanly
        val clamped = SidecarTouchMapper.mapSample(
            sessionId = "sidecar-1",
            action = "down",
            pointerId = 1,
            x = -200f,
            y = 9999f,
            surfaceWidth = 1920,
            surfaceHeight = 1080,
            pressure = 2.5f,
            isStylus = false
        )
        assertEquals(0.0, clamped.normX, 0.001)
        assertEquals(1.0, clamped.normY, 0.001)
        assertEquals(1.0, clamped.pressure, 0.001)
        assertEquals("finger", clamped.toolType)

        // Wire round-trip for ExtDisplayConfigPayload and ExtDisplayTouchPayload
        val config = ExtDisplayConfigPayload(
            sessionId = "sidecar-1",
            enabled = true,
            width = 2560,
            height = 1600,
            fps = 120,
            streamPort = DroidLinkPorts.EXTENDED_DISPLAY_STREAM_PORT,
            codec = "hevc"
        )
        val cfgJson = ProtocolCodec.json.encodeToString(ExtDisplayConfigPayload.serializer(), config)
        val cfgDecoded = ProtocolCodec.json.decodeFromString(ExtDisplayConfigPayload.serializer(), cfgJson)
        assertEquals(config, cfgDecoded)

        val touchJson = ProtocolCodec.json.encodeToString(ExtDisplayTouchPayload.serializer(), stylusTouch)
        val touchDecoded = ProtocolCodec.json.decodeFromString(ExtDisplayTouchPayload.serializer(), touchJson)
        assertEquals(stylusTouch, touchDecoded)
    }
}
