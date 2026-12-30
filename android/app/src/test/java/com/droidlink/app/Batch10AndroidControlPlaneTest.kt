// Built with DroidLink by Vaibhav Tripathi.
package com.droidlink.app

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.view.accessibility.AccessibilityNodeInfo
import androidx.test.core.app.ApplicationProvider
import com.droidlink.app.control.MediaAndRemoteModule
import com.droidlink.app.input.WirelessTrackpadClient
import com.droidlink.app.mirror.DroidLinkAccessibilityService
import com.droidlink.app.mirror.ZeroAdbMirrorModule
import com.droidlink.app.protocol.DroidLinkTransportRouter
import com.droidlink.app.protocol.MessageTypes
import com.droidlink.app.protocol.MirrorInputPayload
import com.droidlink.app.protocol.ProtocolCodec
import com.droidlink.app.protocol.RawWireEnvelope
import com.droidlink.app.security.LanStrictModeGuard
import com.macconnect.app.network.PeerSessionManager
import com.macconnect.app.protocol.NotificationDismissPayload
import com.macconnect.app.protocol.WireProtocol
import com.macconnect.app.security.IdentityStore
import com.macconnect.app.service.MacConnectRepository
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
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], application = android.app.Application::class)
@ConscryptMode(ConscryptMode.Mode.OFF)
class Batch10AndroidControlPlaneTest {

    private class RecordingRouter : DroidLinkTransportRouter {
        override val localDeviceId: String = "android-batch10b-test"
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
            synchronized(sentFrames) {
                sentFrames.add(type to encoded)
            }
        }
    }

    // -------------------------------------------------------------------------
    // 1. MediaAndRemoteModule uses registered MacConnectNotificationListener
    // -------------------------------------------------------------------------

    @Test
    fun mediaAndRemoteModule_referencesMacConnectNotificationListenerAndExposesAccessState() {
        val context = ApplicationProvider.getApplicationContext<android.app.Application>()
        val router = RecordingRouter()
        val module = MediaAndRemoteModule(context = context, router = router)

        assertEquals(
            "com.macconnect.app.sync.MacConnectNotificationListener",
            module.listenerComponent.className
        )
        assertFalse(
            "Must never reference deleted DroidLinkNotificationListenerService",
            module.listenerComponent.className.contains("DroidLinkNotificationListenerService")
        )
        assertNotNull(module.isNotificationAccessGranted)
        assertFalse(
            "Robolectric default context should report Notification Access not granted without throwing",
            module.refreshNotificationAccessStatus()
        )
    }

    // -------------------------------------------------------------------------
    // 2. WirelessTrackpadClient USB/WS fallback on loopback & null-host error
    // -------------------------------------------------------------------------

    @Test
    fun wirelessTrackpadClient_usesUsbWsFallbackForLoopbackAndSurfacesDisconnectedError() {
        val router = RecordingRouter()

        // 127.0.0.1 (USB TCP-only port forwarding) -> USB/WS
        val ipv4UsbClient = WirelessTrackpadClient(router = router, macHostProvider = { "127.0.0.1" })
        try {
            ipv4UsbClient.startSession()
            assertTrue("Loopback USB session must become active", ipv4UsbClient.uiState.value.isActive)
            assertEquals("USB/WS", ipv4UsbClient.uiState.value.transportMode)
            assertNull(ipv4UsbClient.uiState.value.errorMessage)
        } finally {
            ipv4UsbClient.stopSession(notifyMac = false)
        }

        // ::1 (IPv6 loopback) -> USB/WS
        val ipv6UsbClient = WirelessTrackpadClient(router = router, macHostProvider = { "::1" })
        try {
            ipv6UsbClient.startSession()
            assertTrue(ipv6UsbClient.uiState.value.isActive)
            assertEquals("USB/WS", ipv6UsbClient.uiState.value.transportMode)
            assertNull(ipv6UsbClient.uiState.value.errorMessage)
        } finally {
            ipv6UsbClient.stopSession(notifyMac = false)
        }

        // Disconnected / null host -> explicit error guidance
        val disconnectedClient = WirelessTrackpadClient(router = router, macHostProvider = { null })
        disconnectedClient.startSession()
        assertFalse("Disconnected trackpad must not report active", disconnectedClient.uiState.value.isActive)
        assertEquals("Connect to a paired Mac first", disconnectedClient.uiState.value.errorMessage)
    }

    // -------------------------------------------------------------------------
    // 3. PeerSessionManager JSON payload routing for V2 vs V1 notification_dismiss
    // -------------------------------------------------------------------------

    @Test
    fun peerSessionManager_routesV2AndV1NotificationDismissUsingStructuredJsonPayload() {
        val identityStore = IdentityStore.createEphemeralForTest("Pixel-Batch10B")
        val manager = PeerSessionManager(identityStore = identityStore, preferredControlPort = 0)

        val v2Dispatched = mutableListOf<String>()
        val v1DismissedKeys = mutableListOf<String>()
        manager.events = object : PeerSessionManager.Events {
            override fun onV2EnvelopeReceived(rawJson: String) {
                v2Dispatched.add(rawJson)
            }

            override fun onNotificationDismissRequested(notifKey: String) {
                v1DismissedKeys.add(notifKey)
            }
        }

        // V2 envelope with JSON "key" inside payload AND "notifKey" appearing as a substring in another field
        val v2RawWithNotifKeySubstring = """
            {
              "v": 2,
              "id": "env-v2-1",
              "type": "notification_dismiss",
              "ts": 1750000001000,
              "deviceId": "mac-studio",
              "payload": {
                "key": "0|com.whatsapp|42|null|10200",
                "packageName": "com.example.notifKey.mention"
              }
            }
        """.trimIndent()

        manager.routeNotificationEnvelope(
            WireProtocol.MessageType.NOTIFICATION_DISMISS,
            v2RawWithNotifKeySubstring
        )
        assertEquals(
            "V2 notification_dismiss with JSON key must route to onV2EnvelopeReceived even if notifKey appears elsewhere",
            1,
            v2Dispatched.size
        )
        assertTrue("V1 dismiss handler must not fire for V2 payload", v1DismissedKeys.isEmpty())

        // V1 envelope with JSON "notifKey" inside payload (and no "key")
        val v1Raw = WireProtocol.encodeEnvelope(
            type = WireProtocol.MessageType.NOTIFICATION_DISMISS,
            deviceId = "mac-studio",
            payload = NotificationDismissPayload(notifKey = "0|com.slack|77|tag|10300")
        )
        manager.routeNotificationEnvelope(WireProtocol.MessageType.NOTIFICATION_DISMISS, v1Raw)
        assertEquals(listOf("0|com.slack|77|tag|10300"), v1DismissedKeys)
        assertEquals("V2 handler count must remain unchanged for V1 dismiss", 1, v2Dispatched.size)
    }

    // -------------------------------------------------------------------------
    // 4. MacConnectRepository.sendClipboardNow() dispatches via V2 ClipboardHistoryModule
    // -------------------------------------------------------------------------

    @Test
    fun macConnectRepository_sendClipboardNow_dispatchesThroughV2ClipboardHistoryAndRespectsPrivacyShield() {
        val context = ApplicationProvider.getApplicationContext<android.app.Application>()
        val identityStore = IdentityStore.createEphemeralForTest("Pixel-Clip-10B")
        val repo = MacConnectRepository(context = context, identityStoreOverride = identityStore)

        val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
        cm.setPrimaryClip(ClipData.newPlainText("DroidLinkTest", "Batch10B Unified V2 Clip"))

        // When disconnected, shows clear guidance and does not push
        repo.isConnectedOverrideForTest = { false }
        repo.sendClipboardNow()
        assertEquals("Connect to your Mac first", repo.connectionState.value.handoffNotice)

        // When connected, dispatches through V2 ClipboardHistoryModule (MessageTypes.CLIPBOARD_PUSH)
        val droppedTypeLatch = CountDownLatch(1)
        val capturedV2Type = AtomicReference<String?>(null)
        repo.v2Bridge.onTransportDropped = { type, _ ->
            capturedV2Type.set(type)
            droppedTypeLatch.countDown()
        }

        repo.isConnectedOverrideForTest = { true }
        repo.sendClipboardNow()

        assertTrue(
            "ClipboardHistoryModule should invoke v2Bridge.router.send with CLIPBOARD_PUSH",
            droppedTypeLatch.await(3, TimeUnit.SECONDS)
        )
        assertEquals(MessageTypes.CLIPBOARD_PUSH, capturedV2Type.get())
        assertEquals(
            "Not connected to Mac — action not sent",
            repo.v2Bridge.lastTransportError.value
        )
        assertEquals(
            "Batch10B Unified V2 Clip",
            repo.v2Bridge.clipboardHistory.history.value.firstOrNull()?.text
        )
        assertEquals("Clipboard synced to Mac", repo.connectionState.value.handoffNotice)

        // Verify Privacy Shield blocks sensitive foreground apps with clear notice
        repo.v2Bridge.privacyShield.onForegroundPackageChanged("com.onepassword.android")
        cm.setPrimaryClip(ClipData.newPlainText("Secret", "top-secret-password-999"))
        repo.sendClipboardNow()
        assertEquals("Blocked by Privacy Shield", repo.connectionState.value.handoffNotice)
        assertFalse(
            "Blocked sensitive clip must not enter V2 history",
            repo.v2Bridge.clipboardHistory.history.value.any { it.text == "top-secret-password-999" }
        )

        // Verify V1 remote clip recording unifies history without re-echoing
        repo.v2Bridge.privacyShield.onForegroundPackageChanged("com.android.chrome")
        repo.v2Bridge.clipboardHistory.recordExternalRemoteClip(
            text = "From Mac V1 Bridge",
            mimeType = "text/plain",
            sourceApp = "Mac"
        )
        assertEquals(
            "From Mac V1 Bridge",
            repo.v2Bridge.clipboardHistory.history.value.firstOrNull()?.text
        )
    }

    // -------------------------------------------------------------------------
    // 5. Accessibility text injection, ZeroAdbMirror throttle, & LanStrictModeGuard
    // -------------------------------------------------------------------------

    @Test
    fun accessibilityTextInjection_mirrorThrottle_andLanStrictModeGuardInvariant() = runBlocking {
        // Hint text must be treated as empty buffer (never concatenated onto hint placeholder)
        val (hintReplaced, hintCursor) = DroidLinkAccessibilityService.computeTextEdit(
            rawText = "Search messages…",
            isShowingHint = true,
            selectionStart = 0,
            selectionEnd = 0,
            incomingText = "hello"
        )
        assertEquals("hello", hintReplaced)
        assertEquals(5, hintCursor)

        // Active selection replacement + cursor placement right after inserted text
        val (selReplaced, selCursor) = DroidLinkAccessibilityService.computeTextEdit(
            rawText = "Hello World!",
            isShowingHint = false,
            selectionStart = 6,
            selectionEnd = 11,
            incomingText = "DroidLink"
        )
        assertEquals("Hello DroidLink!", selReplaced)
        assertEquals(15, selCursor)

        // Backspace deletes character before cursor
        val (bsText, bsCursor) = DroidLinkAccessibilityService.computeTextEdit(
            rawText = "DroidLink",
            isShowingHint = false,
            selectionStart = 5,
            selectionEnd = 5,
            incomingText = "\b"
        )
        assertEquals("DroiLink", bsText)
        assertEquals(4, bsCursor)

        // Masked OEM password field must refuse ACTION_SET_TEXT to prevent bullet corruption
        val maskedPasswordNode = AccessibilityNodeInfo.obtain()
        try {
            maskedPasswordNode.isPassword = true
            maskedPasswordNode.text = "••••••"
            assertFalse(
                "OEM-masked password node must be skipped safely",
                DroidLinkAccessibilityService.injectTextIntoNode(maskedPasswordNode, "a")
            )
        } finally {
            @Suppress("DEPRECATION")
            maskedPasswordNode.recycle()
        }

        // ZeroAdbMirrorModule throttles Accessibility-missing status alerts to once per 4s
        val context = ApplicationProvider.getApplicationContext<android.app.Application>()
        val router = RecordingRouter()
        val mirrorModule = ZeroAdbMirrorModule(
            context = context,
            router = router,
            macHostsProvider = { listOf("192.168.1.44") }
        )
        val tapRaw = ProtocolCodec.encodeEnvelope(
            type = MessageTypes.MIRROR_INPUT,
            deviceId = "mac-1",
            targetDeviceId = router.localDeviceId,
            payload = MirrorInputPayload(action = "tap", normX = 0.5, normY = 0.5),
            serializer = MirrorInputPayload.serializer()
        )
        val tapEnv = ProtocolCodec.json.decodeFromString(RawWireEnvelope.serializer(), tapRaw)
        mirrorModule.handle(tapEnv)
        mirrorModule.handle(tapEnv)
        mirrorModule.handle(tapEnv)

        assertTrue("accessibilityWarning must flip true when input fails without service", mirrorModule.accessibilityWarning.value)
        val alertStatusCount = synchronized(router.sentFrames) {
            router.sentFrames.count { (type, frame) ->
                type == MessageTypes.MIRROR_STATUS && frame.contains("Enable DroidLink Accessibility Service")
            }
        }
        assertEquals("Repeated unhandled taps within 4s must emit only 1 throttled accessibility alert", 1, alertStatusCount)

        // Preserve non-negotiable LanStrictModeGuard CGNAT invariant
        assertFalse(LanStrictModeGuard.isHostAllowedInStrictLan("100.64.0.9"))
    }
}
