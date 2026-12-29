// Built with DroidLink by Vaibhav Tripathi.
package com.droidlink.app

import android.view.KeyEvent
import androidx.test.core.app.ApplicationProvider
import com.droidlink.app.audio.ReverseAudioPlayer
import com.droidlink.app.display.MacRemoteDesktopModule
import com.droidlink.app.display.RemoteInputMode
import com.droidlink.app.display.RemoteModifierToolbarState
import com.droidlink.app.display.RemoteResolutionPreset
import com.droidlink.app.display.RemoteWorkstationViewport
import com.droidlink.app.input.MacKeyCodes
import com.droidlink.app.input.MacKeyModifiers
import com.droidlink.app.protocol.DroidLinkCapabilities
import com.droidlink.app.protocol.DroidLinkPorts
import com.droidlink.app.protocol.DroidLinkTransportRouter
import com.droidlink.app.protocol.MacRemoteDesktopConfigPayload
import com.droidlink.app.protocol.MacRemoteDesktopInputPayload
import com.droidlink.app.protocol.MacRemoteDesktopStatusPayload
import com.droidlink.app.protocol.MessageTypes
import com.droidlink.app.protocol.ProtocolCodec
import com.droidlink.app.protocol.RawWireEnvelope
import com.droidlink.app.security.LanStrictModeGuard
import com.macconnect.app.protocol.InputGuard
import com.macconnect.app.protocol.WireProtocol
import kotlinx.coroutines.Dispatchers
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
import javax.net.ssl.SSLSocketFactory

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], application = android.app.Application::class)
@ConscryptMode(ConscryptMode.Mode.OFF)
class MacRemoteDesktopTest {

    private class RecordingRouter : DroidLinkTransportRouter {
        override val localDeviceId: String = "android-batch7d2-test"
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

        fun <T> decodedPayloads(type: String, serializer: KSerializer<T>): List<T> {
            return sentFrames.filter { it.first == type }.map { (_, raw) ->
                val env = ProtocolCodec.json.decodeFromString(RawWireEnvelope.serializer(), raw)
                ProtocolCodec.decodePayload(env, serializer)
            }
        }
    }

    private fun <T> makeEnvelope(type: String, payload: T, serializer: KSerializer<T>): RawWireEnvelope {
        val raw = ProtocolCodec.encodeEnvelope(
            type = type,
            deviceId = "mac-mini-headless-1",
            targetDeviceId = "android-batch7d2-test",
            payload = payload,
            serializer = serializer
        )
        return ProtocolCodec.json.decodeFromString(RawWireEnvelope.serializer(), raw)
    }

    private fun buildModule(
        router: RecordingRouter,
        reverseAudioPlayer: ReverseAudioPlayer? = null,
        auditSink: MutableList<Triple<String, String, String>> = mutableListOf()
    ): Pair<MacRemoteDesktopModule, ReverseAudioPlayer> {
        val context = ApplicationProvider.getApplicationContext<android.app.Application>()
        val audio = reverseAudioPlayer ?: ReverseAudioPlayer(
            context = context,
            router = router,
            localIpProvider = { "192.168.1.42" }
        )
        val module = MacRemoteDesktopModule(
            context = context,
            router = router,
            socketFactoryProvider = { SSLSocketFactory.getDefault() as SSLSocketFactory },
            macHostsProvider = { listOf("192.168.1.20") },
            reverseAudioPlayer = audio,
            onAuditEvent = { e, a, d -> auditSink.add(Triple(e, a, d)) },
            ioDispatcher = Dispatchers.Unconfined
        )
        return module to audio
    }

    // -------------------------------------------------------------------------
    // 1. ProtocolCodec round-trip, partial-JSON resilience & capability parity
    // -------------------------------------------------------------------------

    @Test
    fun protocolPayloads_roundTripPartialJsonDefaultsAndCapabilities() {
        assertEquals(47930, DroidLinkPorts.MAC_REMOTE_DESKTOP_STREAM_PORT)
        assertEquals(47930, WireProtocol.MAC_REMOTE_DESKTOP_STREAM_PORT)
        assertEquals("mac_remote_desktop_v3", DroidLinkCapabilities.MAC_REMOTE_DESKTOP_V3)
        assertTrue(DroidLinkCapabilities.MAC_REMOTE_DESKTOP_V3 in DroidLinkCapabilities.defaultFullV3)
        assertTrue(WireProtocol.Capabilities.MAC_REMOTE_DESKTOP_V3 in WireProtocol.Capabilities.defaultV2)

        val config = MacRemoteDesktopConfigPayload(
            sessionId = "rd-sess-01",
            enabled = true,
            displayMode = "virtual_headless",
            width = 2560,
            height = 1440,
            hiDpi = true,
            fps = 60,
            bitrateBps = 18_000_000,
            streamPort = DroidLinkPorts.MAC_REMOTE_DESKTOP_STREAM_PORT,
            codec = "hevc",
            privacyCurtainEnabled = true,
            reverseAudioRequested = true
        )
        val cfgJson = ProtocolCodec.json.encodeToString(MacRemoteDesktopConfigPayload.serializer(), config)
        val cfgDecoded = ProtocolCodec.json.decodeFromString(MacRemoteDesktopConfigPayload.serializer(), cfgJson)
        assertEquals(config, cfgDecoded)

        val status = MacRemoteDesktopStatusPayload(
            sessionId = "rd-sess-01",
            active = true,
            usingVirtualDisplay = true,
            headlessDetected = true,
            physicalDisplayCount = 0,
            actualWidth = 2560,
            actualHeight = 1440,
            actualFps = 59.8,
            hiDpi = true,
            bitrateBps = 18_000_000,
            streamPort = 47930,
            codec = "hevc",
            privacyCurtainActive = true,
            powerAssertionActive = true,
            unattendedAllowed = true,
            screenRecordingGranted = true,
            accessibilityGranted = true,
            message = "Headless virtual display active",
            fallbackGuidance = null
        )
        val statusJson = ProtocolCodec.json.encodeToString(MacRemoteDesktopStatusPayload.serializer(), status)
        val statusDecoded = ProtocolCodec.json.decodeFromString(MacRemoteDesktopStatusPayload.serializer(), statusJson)
        assertEquals(status, statusDecoded)

        val input = MacRemoteDesktopInputPayload(
            sessionId = "rd-sess-01",
            seq = 42L,
            kind = "click",
            dx = 12.5,
            dy = -4.25,
            normX = 0.72,
            normY = 0.31,
            button = 1,
            clickCount = 2,
            isDown = true,
            macKeyCode = MacKeyCodes.KEY_SPACE,
            modifiersMask = MacKeyModifiers.COMMAND,
            text = "hello"
        )
        val inputJson = ProtocolCodec.json.encodeToString(MacRemoteDesktopInputPayload.serializer(), input)
        val inputDecoded = ProtocolCodec.json.decodeFromString(MacRemoteDesktopInputPayload.serializer(), inputJson)
        assertEquals(input, inputDecoded)

        // Partial-JSON resilience (forward/backward compatibility with omitted optional keys)
        val partialCfg = ProtocolCodec.json.decodeFromString(
            MacRemoteDesktopConfigPayload.serializer(),
            """{"sessionId":"partial-1","enabled":true}"""
        )
        assertEquals("partial-1", partialCfg.sessionId)
        assertTrue(partialCfg.enabled)
        assertEquals("auto", partialCfg.displayMode)
        assertEquals(1920, partialCfg.width)
        assertEquals(1080, partialCfg.height)
        assertEquals(47930, partialCfg.streamPort)
        assertEquals("hevc", partialCfg.codec)

        val partialStatus = ProtocolCodec.json.decodeFromString(
            MacRemoteDesktopStatusPayload.serializer(),
            """{"sessionId":"partial-1","active":true}"""
        )
        assertEquals("partial-1", partialStatus.sessionId)
        assertTrue(partialStatus.active)
        assertFalse(partialStatus.usingVirtualDisplay)
        assertEquals(47930, partialStatus.streamPort)

        val partialInput = ProtocolCodec.json.decodeFromString(
            MacRemoteDesktopInputPayload.serializer(),
            """{"sessionId":"partial-1","kind":"move_rel","dx":3.0,"dy":4.0}"""
        )
        assertEquals("move_rel", partialInput.kind)
        assertEquals(3.0, partialInput.dx, 0.001)
        assertEquals(4.0, partialInput.dy, 0.001)
        assertEquals(0.5, partialInput.normX, 0.001)
        assertNull(partialInput.macKeyCode)
    }

    // -------------------------------------------------------------------------
    // 2. RemoteWorkstationViewport zoom/pan bounds & inverse coordinate mapping
    // -------------------------------------------------------------------------

    @Test
    fun viewport_zoomPanClampingAndAspectFitInverseProjection() {
        val viewport = RemoteWorkstationViewport(minScale = 1.0f, maxScale = 5.0f)

        // Scale clamps cleanly to [1.0, 5.0]
        viewport.applyTransform(
            zoomChange = 10.0f,
            panDxPx = 9999f,
            panDyPx = -9999f,
            containerWidthPx = 1000f,
            containerHeightPx = 2000f
        )
        assertEquals(5.0f, viewport.scale, 0.001f)
        // maxPanX = 1000 * (5 - 1) / 2 = 2000, maxPanY = 2000 * (5 - 1) / 2 = 4000
        assertEquals(2000f, viewport.panOffsetX, 0.01f)
        assertEquals(-4000f, viewport.panOffsetY, 0.01f)

        // Reset restores 1.0x centered state
        viewport.reset()
        assertEquals(1.0f, viewport.scale, 0.001f)
        assertEquals(0.0f, viewport.panOffsetX, 0.001f)
        assertEquals(0.0f, viewport.panOffsetY, 0.001f)

        // Letterboxed case: portrait phone (1080x2400) displaying 16:9 Mac desktop (1920x1080)
        // Unzoomed video rect: width = 1080, height = 607.5, left = 0, top = 896.25
        val (centerX, centerY) = viewport.screenToNormalizedDesktop(
            touchXPx = 540f,
            touchYPx = 1200f,
            containerWidthPx = 1080f,
            containerHeightPx = 2400f,
            streamWidth = 1920,
            streamHeight = 1080
        )
        assertEquals(0.5, centerX, 0.002)
        assertEquals(0.5, centerY, 0.002)

        // Zoom 2x and pan (+200px X, -100px Y): forward projection then inverse projection must match!
        viewport.applyTransform(
            zoomChange = 2.0f,
            panDxPx = 200f,
            panDyPx = -100f,
            containerWidthPx = 1080f,
            containerHeightPx = 2400f
        )
        assertEquals(2.0f, viewport.scale, 0.001f)
        val targetNormX = 0.25
        val targetNormY = 0.75
        val (screenX, screenY) = viewport.normalizedDesktopToScreen(
            normX = targetNormX,
            normY = targetNormY,
            containerWidthPx = 1080f,
            containerHeightPx = 2400f,
            streamWidth = 1920,
            streamHeight = 1080
        )
        val (roundTripX, roundTripY) = viewport.screenToNormalizedDesktop(
            touchXPx = screenX,
            touchYPx = screenY,
            containerWidthPx = 1080f,
            containerHeightPx = 2400f,
            streamWidth = 1920,
            streamHeight = 1080
        )
        assertEquals(targetNormX, roundTripX, 0.001)
        assertEquals(targetNormY, roundTripY, 0.001)

        // Pillarboxed case: ultrawide container (2400x1080) displaying 4:3 stream (1600x1200)
        viewport.reset()
        val (pillarLeftX, pillarTopY) = viewport.screenToNormalizedDesktop(
            touchXPx = 0f,
            touchYPx = 0f,
            containerWidthPx = 2400f,
            containerHeightPx = 1080f,
            streamWidth = 1600,
            streamHeight = 1200
        )
        assertEquals(0.0, pillarLeftX, 0.001)
        assertEquals(0.0, pillarTopY, 0.001)

        // Match Phone Aspect produces encoder-safe even dimensions
        val phonePreset = RemoteResolutionPreset.matchPhoneAspect(1080, 2340)
        assertEquals(0, phonePreset.width % 2)
        assertEquals(0, phonePreset.height % 2)
        assertEquals(1920, phonePreset.width)
        assertTrue(phonePreset.height in 720..1080)
    }

    // -------------------------------------------------------------------------
    // 3. Trackpad Mode relative motion, clicks, drag-lock & 2-finger scroll
    // -------------------------------------------------------------------------

    @Test
    fun trackpadMode_moveClickDragLockAndScrollEmitCorrectEnvelopes() {
        val router = RecordingRouter()
        val (module, audio) = buildModule(router)
        try {
            val sessionId = module.startSession(displayMode = "auto")
            module.setInputMode(RemoteInputMode.TRACKPAD)

            // Relative move with acceleration curve
            module.sendTrackpadMove(rawDxDp = 18f, rawDyDp = -12f, dtMs = 16L)
            // Left, right, middle clicks
            module.sendMouseClick(button = 0, clickCount = 1)
            module.sendMouseClick(button = 1, clickCount = 1)
            module.sendMouseClick(button = 2, clickCount = 1)
            // Drag lock engage & release
            module.setDragLock(true)
            assertTrue(module.state.value.modifiers.dragLocked)
            module.setDragLock(false)
            assertFalse(module.state.value.modifiers.dragLocked)
            // Two-finger scroll
            module.sendTwoFingerScroll(dx = -4.5, dy = 16.0)

            val inputs = router.decodedPayloads(
                MessageTypes.MAC_REMOTE_DESKTOP_INPUT,
                MacRemoteDesktopInputPayload.serializer()
            )
            assertEquals(7, inputs.size)
            assertTrue(inputs.all { it.sessionId == sessionId })

            // Verify monotonic seq
            assertEquals(listOf(1L, 2L, 3L, 4L, 5L, 6L, 7L), inputs.map { it.seq })

            // 1: move_rel with positive X, negative Y
            assertEquals("move_rel", inputs[0].kind)
            assertTrue(inputs[0].dx > 0.0)
            assertTrue(inputs[0].dy < 0.0)

            // 2-4: clicks in Trackpad Mode use sentinel normX=-1 so macOS clicks live cursor
            assertEquals("click", inputs[1].kind)
            assertEquals(0, inputs[1].button)
            assertEquals(-1.0, inputs[1].normX, 0.001)
            assertEquals("click", inputs[2].kind)
            assertEquals(1, inputs[2].button)
            assertEquals("click", inputs[3].kind)
            assertEquals(2, inputs[3].button)

            // 5-6: drag lock emits mouse_down then mouse_up
            assertEquals("mouse_down", inputs[4].kind)
            assertTrue(inputs[4].isDown)
            assertEquals("mouse_up", inputs[5].kind)
            assertFalse(inputs[5].isDown)

            // 7: scroll
            assertEquals("scroll", inputs[6].kind)
            assertEquals(-4.5, inputs[6].dx, 0.001)
            assertEquals(16.0, inputs[6].dy, 0.001)
        } finally {
            module.stopSession(notifyMac = false)
            audio.stopStreaming(notifyMac = false)
        }
    }

    // -------------------------------------------------------------------------
    // 4. Sticky modifiers, Esc/Tab/Cmd+Space/Cmd+Tab & soft-keyboard Cmd+C
    // -------------------------------------------------------------------------

    @Test
    fun modifierToolbar_stickyCompositionQuickActionsAndAutoClear() {
        val toolbar = RemoteModifierToolbarState()
        assertEquals(MacKeyModifiers.NONE, toolbar.activeModifiersMask())

        toolbar.toggle(MacKeyModifiers.COMMAND)
        toolbar.toggle(MacKeyModifiers.SHIFT)
        assertEquals(
            MacKeyModifiers.COMMAND or MacKeyModifiers.SHIFT,
            toolbar.activeModifiersMask()
        )
        toolbar.clearStickyModifiers()
        assertEquals(MacKeyModifiers.NONE, toolbar.activeModifiersMask())

        val router = RecordingRouter()
        val (module, audio) = buildModule(router)
        try {
            module.startSession(displayMode = "auto")

            // Esc key
            assertTrue(module.handleAndroidKeyCode(KeyEvent.KEYCODE_ESCAPE))
            // Tab key
            assertTrue(module.handleAndroidKeyCode(KeyEvent.KEYCODE_TAB))
            // Spotlight (Cmd+Space)
            module.sendQuickActionSpotlight()
            // App Switcher (Cmd+Tab)
            module.sendQuickActionAppSwitcher()
            // Sticky Cmd + soft keyboard "c" -> routes as key combo (KEY_C + COMMAND) & clears sticky
            module.toggleModifier(MacKeyModifiers.COMMAND)
            assertTrue(module.state.value.modifiers.cmdActive)
            module.sendSoftKeyboardText("c")
            assertFalse(module.state.value.modifiers.cmdActive)
            assertEquals(MacKeyModifiers.NONE, module.modifierState.activeModifiersMask())

            // Plain soft keyboard text without modifiers emits kind = "text"
            module.sendSoftKeyboardText("DroidLink")

            val inputs = router.decodedPayloads(
                MessageTypes.MAC_REMOTE_DESKTOP_INPUT,
                MacRemoteDesktopInputPayload.serializer()
            )
            // 5 key combos (2 events each: down + up) + 1 text event = 11 events
            assertEquals(11, inputs.size)

            // Esc down/up
            assertEquals(MacKeyCodes.KEY_ESCAPE, inputs[0].macKeyCode)
            assertTrue(inputs[0].isDown)
            assertEquals(MacKeyCodes.KEY_ESCAPE, inputs[1].macKeyCode)
            assertFalse(inputs[1].isDown)

            // Tab down/up
            assertEquals(MacKeyCodes.KEY_TAB, inputs[2].macKeyCode)

            // Spotlight Cmd+Space
            assertEquals(MacKeyCodes.KEY_SPACE, inputs[4].macKeyCode)
            assertEquals(MacKeyModifiers.COMMAND, inputs[4].modifiersMask)

            // App Switcher Cmd+Tab
            assertEquals(MacKeyCodes.KEY_TAB, inputs[6].macKeyCode)
            assertEquals(MacKeyModifiers.COMMAND, inputs[6].modifiersMask)

            // Sticky Cmd+C
            assertEquals(MacKeyCodes.KEY_C, inputs[8].macKeyCode)
            assertEquals(MacKeyModifiers.COMMAND, inputs[8].modifiersMask)

            // Plain text
            assertEquals("text", inputs[10].kind)
            assertEquals("DroidLink", inputs[10].text)
            assertEquals(MacKeyModifiers.NONE, inputs[10].modifiersMask)
        } finally {
            module.stopSession(notifyMac = false)
            audio.stopStreaming(notifyMac = false)
        }
    }

    // -------------------------------------------------------------------------
    // 5. Session lifecycle, headless virtual status, Reverse Audio & VPN policy
    // -------------------------------------------------------------------------

    @Test
    fun lifecycle_headlessStatusReverseAudioAndDirectVpnLanStrictPolicy() = runBlocking {
        val router = RecordingRouter()
        val auditEvents = mutableListOf<Triple<String, String, String>>()
        val (module, audio) = buildModule(router, auditSink = auditEvents)
        try {
            val sid = module.startSession(
                displayMode = "auto",
                width = 1920,
                height = 1080,
                privacyCurtainEnabled = true,
                targetDeviceId = "mac-mini-headless-1"
            )
            assertTrue(module.state.value.active)
            assertTrue(module.state.value.connecting)
            assertEquals(sid, module.state.value.sessionId)
            assertTrue(auditEvents.any { it.first == "REMOTE_DESKTOP_START" })

            val startConfigs = router.decodedPayloads(
                MessageTypes.MAC_REMOTE_DESKTOP_CONFIG,
                MacRemoteDesktopConfigPayload.serializer()
            )
            assertEquals(1, startConfigs.size)
            assertTrue(startConfigs[0].enabled)
            assertTrue(startConfigs[0].privacyCurtainEnabled)
            assertEquals(47930, startConfigs[0].streamPort)

            // Incoming macOS status confirming headless virtual display + privacy curtain active
            module.handle(
                makeEnvelope(
                    MessageTypes.MAC_REMOTE_DESKTOP_STATUS,
                    MacRemoteDesktopStatusPayload(
                        sessionId = sid,
                        active = true,
                        usingVirtualDisplay = true,
                        headlessDetected = true,
                        physicalDisplayCount = 0,
                        actualWidth = 1920,
                        actualHeight = 1080,
                        actualFps = 60.0,
                        hiDpi = true,
                        bitrateBps = 14_000_000,
                        streamPort = 47930,
                        codec = "hevc",
                        privacyCurtainActive = true,
                        powerAssertionActive = true,
                        unattendedAllowed = true,
                        screenRecordingGranted = true,
                        accessibilityGranted = true
                    ),
                    MacRemoteDesktopStatusPayload.serializer()
                )
            )
            val liveState = module.state.value
            assertTrue(liveState.active)
            assertFalse(liveState.connecting)
            assertTrue(liveState.usingVirtualDisplay)
            assertTrue(liveState.headlessDetected)
            assertEquals(0, liveState.physicalDisplayCount)
            assertTrue(liveState.privacyCurtainActive)
            assertTrue(liveState.powerAssertionActive)
            assertEquals(60.0, liveState.liveFps, 0.01)

            // Live Reverse Audio toggle delegates cleanly to ReverseAudioPlayer
            assertFalse(audio.uiState.value.isStreaming)
            module.toggleReverseAudio()
            assertTrue(module.state.value.reverseAudioRequested)
            assertTrue(audio.uiState.value.isStreaming)
            module.toggleReverseAudio()
            assertFalse(module.state.value.reverseAudioRequested)
            assertFalse(audio.uiState.value.isStreaming)

            // Stop session sends enabled=false config and clears active flags
            module.stopSession(notifyMac = true)
            assertFalse(module.state.value.active)
            assertFalse(module.state.value.privacyCurtainActive)
            assertTrue(auditEvents.any { it.first == "REMOTE_DESKTOP_STOP" })

            val allConfigs = router.decodedPayloads(
                MessageTypes.MAC_REMOTE_DESKTOP_CONFIG,
                MacRemoteDesktopConfigPayload.serializer()
            )
            assertNotNull(allConfigs.lastOrNull())
            assertFalse(allConfigs.last().enabled)
        } finally {
            module.stopSession(notifyMac = false)
            audio.stopStreaming(notifyMac = false)
        }

        // Direct Continuity Peer Address & LAN-only Strict Mode Policy Verification:
        // LAN private IPv4 and USB loopback always permitted
        assertTrue(InputGuard.isDirectContinuityPeerAddress("192.168.1.20", lanOnlyStrict = false))
        assertTrue(InputGuard.isDirectContinuityPeerAddress("192.168.1.20", lanOnlyStrict = true))
        assertTrue(InputGuard.isDirectContinuityPeerAddress("127.0.0.1", lanOnlyStrict = false))
        assertTrue(InputGuard.isDirectContinuityPeerAddress("127.0.0.1", lanOnlyStrict = true))

        // Tailscale / Mesh VPN CGNAT 100.64.0.0/10 permitted when LAN-only strict mode is OFF,
        // blocked when LAN-only strict mode is ON
        assertTrue(InputGuard.isMeshVpnCgnatIpv4("100.64.0.9"))
        assertTrue(InputGuard.isMeshVpnCgnatIpv4("100.127.255.254"))
        assertFalse(InputGuard.isMeshVpnCgnatIpv4("100.63.255.254"))
        assertFalse(InputGuard.isMeshVpnCgnatIpv4("100.128.0.1"))

        assertTrue(InputGuard.isDirectContinuityPeerAddress("100.64.0.9", lanOnlyStrict = false))
        assertFalse(InputGuard.isDirectContinuityPeerAddress("100.64.0.9", lanOnlyStrict = true))

        // Preserve existing LanStrictModeGuard contract (Batch2CoreEnginesTest invariant)
        assertFalse(LanStrictModeGuard.isHostAllowedInStrictLan("100.64.0.9"))

        // Public WAN IP always rejected
        assertFalse(InputGuard.isDirectContinuityPeerAddress("8.8.8.8", lanOnlyStrict = false))
        assertFalse(InputGuard.isDirectContinuityPeerAddress("8.8.8.8", lanOnlyStrict = true))
        assertFalse(InputGuard.isAllowedPeerAddress("8.8.8.8"))
    }
}
