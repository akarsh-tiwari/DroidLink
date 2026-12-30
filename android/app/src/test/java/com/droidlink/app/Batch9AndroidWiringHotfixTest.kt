// Built with DroidLink by Vaibhav Tripathi.
package com.droidlink.app

import android.graphics.SurfaceTexture
import android.view.Surface
import androidx.test.core.app.ApplicationProvider
import com.droidlink.app.audio.ReverseAudioPlayer
import com.droidlink.app.display.MacRemoteDesktopModule
import com.droidlink.app.display.SidecarVideoDecoder
import com.droidlink.app.protocol.CompactQRPayload
import com.droidlink.app.protocol.DroidLinkPorts
import com.droidlink.app.protocol.DroidLinkTransportRouter
import com.droidlink.app.protocol.HostProfileSyncPayload
import com.droidlink.app.protocol.MacRemoteDesktopStatusPayload
import com.droidlink.app.protocol.MessageTypes
import com.droidlink.app.protocol.ProtocolCodec
import com.droidlink.app.protocol.ProximityHandoffConfirmPayload
import com.droidlink.app.protocol.RawWireEnvelope
import com.droidlink.app.proximity.BleProximityEngine
import com.droidlink.app.proximity.ProximityHandoffPayloadDescriptor
import com.droidlink.app.security.LanStrictModeGuard
import com.macconnect.app.ui.isSupportedDroidLinkPairingUri
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.KSerializer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.ConscryptMode
import org.w3c.dom.Element
import java.io.File
import java.io.InputStream
import java.io.OutputStream
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.net.SocketAddress
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference
import javax.net.ssl.HandshakeCompletedListener
import javax.net.ssl.SSLSession
import javax.net.ssl.SSLSocket
import javax.net.ssl.SSLSocketFactory
import javax.xml.parsers.DocumentBuilderFactory

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], application = android.app.Application::class)
@ConscryptMode(ConscryptMode.Mode.OFF)
class Batch9AndroidWiringHotfixTest {

    private class RecordingRouter : DroidLinkTransportRouter {
        override val localDeviceId: String = "android-batch9b-test"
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

    /**
     * Minimal loopback SSLSocket delegating TCP I/O to a real java.net.Socket with a no-op TLS handshake
     * so deterministic bounded-retry socket tests run in milliseconds without Conscrypt/KeyStore.
     */
    private class LoopbackTestSslSocket(
        private val onBeforeConnect: () -> Unit = {}
    ) : SSLSocket() {
        private val delegate = Socket()
        private var enabledProtocolsArr = arrayOf("TLSv1.3", "TLSv1.2")
        private var enabledCiphersArr = arrayOf("TLS_AES_128_GCM_SHA256")

        override fun connect(endpoint: SocketAddress) {
            onBeforeConnect()
            delegate.connect(endpoint)
        }

        override fun connect(endpoint: SocketAddress, timeout: Int) {
            onBeforeConnect()
            delegate.connect(endpoint, timeout)
        }

        override fun setTcpNoDelay(on: Boolean) {
            delegate.tcpNoDelay = on
        }

        override fun setSoTimeout(timeout: Int) {
            delegate.soTimeout = timeout
        }

        override fun getInputStream(): InputStream = delegate.getInputStream()
        override fun getOutputStream(): OutputStream = delegate.getOutputStream()
        override fun close() = delegate.close()
        override fun isClosed(): Boolean = delegate.isClosed

        override fun getSupportedCipherSuites(): Array<String> = enabledCiphersArr
        override fun getEnabledCipherSuites(): Array<String> = enabledCiphersArr
        override fun setEnabledCipherSuites(suites: Array<out String>?) {
            if (suites != null) enabledCiphersArr = suites.map { it }.toTypedArray()
        }

        override fun getSupportedProtocols(): Array<String> = arrayOf("TLSv1.3", "TLSv1.2")
        override fun getEnabledProtocols(): Array<String> = enabledProtocolsArr
        override fun setEnabledProtocols(protocols: Array<out String>?) {
            if (protocols != null) enabledProtocolsArr = protocols.map { it }.toTypedArray()
        }

        override fun getSession(): SSLSession = throw UnsupportedOperationException()
        override fun addHandshakeCompletedListener(listener: HandshakeCompletedListener?) {}
        override fun removeHandshakeCompletedListener(listener: HandshakeCompletedListener?) {}
        override fun startHandshake() {}
        override fun setUseClientMode(mode: Boolean) {}
        override fun getUseClientMode(): Boolean = true
        override fun setNeedClientAuth(need: Boolean) {}
        override fun getNeedClientAuth(): Boolean = false
        override fun setWantClientAuth(want: Boolean) {}
        override fun getWantClientAuth(): Boolean = false
        override fun setEnableSessionCreation(flag: Boolean) {}
        override fun getEnableSessionCreation(): Boolean = true
    }

    private class LoopbackTestSslSocketFactory(
        private val onBeforeConnect: () -> Unit = {}
    ) : SSLSocketFactory() {
        override fun getDefaultCipherSuites(): Array<String> = arrayOf("TLS_AES_128_GCM_SHA256")
        override fun getSupportedCipherSuites(): Array<String> = arrayOf("TLS_AES_128_GCM_SHA256")
        override fun createSocket(): Socket = LoopbackTestSslSocket(onBeforeConnect)
        override fun createSocket(s: Socket?, host: String?, port: Int, autoClose: Boolean): Socket = createSocket()
        override fun createSocket(host: String?, port: Int): Socket = createSocket()
        override fun createSocket(host: String?, port: Int, localHost: InetAddress?, localPort: Int): Socket = createSocket()
        override fun createSocket(host: InetAddress?, port: Int): Socket = createSocket()
        override fun createSocket(address: InetAddress?, port: Int, localAddress: InetAddress?, localPort: Int): Socket = createSocket()
    }

    // -------------------------------------------------------------------------
    // 1. Unified dl2://, droidlink://pair, macconnect://pair QR URI validation
    // -------------------------------------------------------------------------

    @Test
    fun isSupportedDroidLinkPairingUri_acceptsDl2AndLegacyAndRejectsInvalid() {
        val compact = CompactQRPayload(
            v = DroidLinkPorts.PROTOCOL_VERSION,
            id = "mac-studio-01",
            n = "Studio Mac",
            h = listOf("192.168.1.44"),
            p = DroidLinkPorts.WS_PORT,
            fp = "A".repeat(64),
            t = "pair-token-9b"
        )
        val dl2Uri = compact.encodeURI()
        val droidlinkUri = "droidlink://pair?d=mac-1&n=MacBook&i=192.168.1.20&p=47921&x=47922&f=${"B".repeat(64)}&t=tok123&v=3"
        val macconnectUri = "macconnect://pair?d=mac-2&n=MacMini&i=192.168.1.21&p=47921&x=47922&f=${"C".repeat(64)}&t=tok456&v=2"

        assertTrue("Valid dl2:// compact URI must be accepted", isSupportedDroidLinkPairingUri(dl2Uri))
        assertTrue("Valid droidlink://pair URI must be accepted", isSupportedDroidLinkPairingUri(droidlinkUri))
        assertTrue("Valid macconnect://pair URI must be accepted", isSupportedDroidLinkPairingUri(macconnectUri))

        assertFalse("HTTPS URL must be rejected", isSupportedDroidLinkPairingUri("https://example.com"))
        assertFalse("Empty string must be rejected", isSupportedDroidLinkPairingUri(""))
        assertFalse("Whitespace string must be rejected", isSupportedDroidLinkPairingUri("   "))
        assertFalse("Malformed dl2 payload must be rejected", isSupportedDroidLinkPairingUri("dl2://not-base64"))
    }

    // -------------------------------------------------------------------------
    // 2. SidecarVideoDecoder bounded retry recovery & state reset
    // -------------------------------------------------------------------------

    @Test
    fun sidecarVideoDecoder_boundedRetryConnectsAfterInitialRefusalAndResetsOnStopAndError() {
        val loopback = InetAddress.getByName("127.0.0.1")
        val reservedPort = ServerSocket(0, 1, loopback).use { it.localPort }

        val serverHolder = AtomicReference<ServerSocket?>(null)
        val acceptedLatch = CountDownLatch(1)
        val attempts = AtomicInteger(0)

        val factory = LoopbackTestSslSocketFactory(
            onBeforeConnect = {
                val attempt = attempts.incrementAndGet()
                // Bind server right before attempt 3 so attempts 1 & 2 hit real ConnectException
                if (attempt == 3 && serverHolder.get() == null) {
                    val srv = ServerSocket(reservedPort, 1, loopback)
                    if (serverHolder.compareAndSet(null, srv)) {
                        Thread {
                            runCatching {
                                val client = srv.accept()
                                acceptedLatch.countDown()
                                // Keep socket open until client stops
                                runCatching { client.getInputStream().read() }
                                runCatching { client.close() }
                            }
                        }.start()
                    } else {
                        runCatching { srv.close() }
                    }
                }
            }
        )

        val surfaceTexture = SurfaceTexture(0)
        val surface = Surface(surfaceTexture)
        val errorRef = AtomicReference<String?>(null)
        val decoder = SidecarVideoDecoder(
            socketFactoryProvider = { factory },
            macHostsProvider = { listOf("127.0.0.1") },
            onStatsUpdated = { _, _, _, _ -> },
            onError = { errorRef.set(it) },
            streamLabel = "Mac Remote Desktop",
            maxConnectRetries = 8,
            initialRetryDelayMs = 25L
        )

        try {
            decoder.start(surface = surface, port = reservedPort)
            assertTrue("Decoder should connect via bounded retries", acceptedLatch.await(5, TimeUnit.SECONDS))
            assertTrue("Expected at least 3 connect attempts", attempts.get() >= 3)
            assertTrue("Decoder must report connected/connecting while stream is open", decoder.isConnectedOrConnecting)

            decoder.stop()
            assertFalse("Decoder must clear isConnectedOrConnecting on stop()", decoder.isConnectedOrConnecting)
        } finally {
            decoder.stop()
            runCatching { serverHolder.get()?.close() }
        }

        // Verify failure path resets isConnectedOrConnecting and uses custom streamLabel
        val failLatch = CountDownLatch(1)
        val failMessage = AtomicReference<String?>(null)
        val failingDecoder = SidecarVideoDecoder(
            socketFactoryProvider = { throw IllegalStateException("offline") },
            macHostsProvider = { listOf("127.0.0.1") },
            onStatsUpdated = { _, _, _, _ -> },
            onError = { msg ->
                failMessage.set(msg)
                failLatch.countDown()
            },
            streamLabel = "Mac Remote Desktop",
            maxConnectRetries = 2,
            initialRetryDelayMs = 15L
        )
        try {
            failingDecoder.start(surface = surface, port = reservedPort)
            assertTrue("Error callback must fire when stream is unreachable", failLatch.await(3, TimeUnit.SECONDS))
            assertFalse("isConnectedOrConnecting must reset after error", failingDecoder.isConnectedOrConnecting)
            assertTrue(
                "Error message should include streamLabel",
                failMessage.get()?.contains("Mac Remote Desktop") == true
            )
        } finally {
            failingDecoder.stop()
            surface.release()
            surfaceTexture.release()
        }
    }

    // -------------------------------------------------------------------------
    // 3. MacRemoteDesktopModule error recovery + Protocol V2 Swift parity
    // -------------------------------------------------------------------------

    @Test
    fun macRemoteDesktop_restartsDecoderAfterErrorOnActiveStatus_andProtocolV2SwiftFieldParity() = runBlocking {
        val context = ApplicationProvider.getApplicationContext<android.app.Application>()
        val router = RecordingRouter()
        val audio = ReverseAudioPlayer(
            context = context,
            router = router,
            localIpProvider = { "192.168.1.42" }
        )

        val factoryCalls = AtomicInteger(0)
        val secondCallLatch = CountDownLatch(1)
        val firstErrorLatch = CountDownLatch(1)

        val module = MacRemoteDesktopModule(
            context = context,
            router = router,
            socketFactoryProvider = {
                val callNum = factoryCalls.incrementAndGet()
                if (callNum >= 2) {
                    secondCallLatch.countDown()
                }
                throw IllegalStateException("simulated startup race #$callNum")
            },
            macHostsProvider = { listOf("127.0.0.1") },
            reverseAudioPlayer = audio,
            ioDispatcher = Dispatchers.Unconfined
        )

        val surfaceTexture = SurfaceTexture(0)
        val surface = Surface(surfaceTexture)
        try {
            module.attachSurfaceAndStartDecoder(surface)
            val deadline = System.currentTimeMillis() + 3_000L
            while (module.state.value.errorMessage == null && System.currentTimeMillis() < deadline) {
                Thread.sleep(20L)
            }
            if (module.state.value.errorMessage != null) {
                firstErrorLatch.countDown()
            }
            assertTrue("First connect failure should surface error", firstErrorLatch.await(1, TimeUnit.SECONDS))
            assertTrue("Error should use Mac Remote Desktop label", module.state.value.errorMessage?.contains("Mac Remote Desktop") == true)

            val activeStatus = MacRemoteDesktopStatusPayload(
                sessionId = "rd-recover-1",
                active = true,
                actualWidth = 1920,
                actualHeight = 1080,
                actualFps = 60.0,
                streamPort = DroidLinkPorts.MAC_REMOTE_DESKTOP_STREAM_PORT,
                codec = "hevc",
                message = "Stream ready"
            )
            val rawEnv = ProtocolCodec.encodeEnvelope(
                type = MessageTypes.MAC_REMOTE_DESKTOP_STATUS,
                deviceId = "mac-mini-1",
                targetDeviceId = router.localDeviceId,
                payload = activeStatus,
                serializer = MacRemoteDesktopStatusPayload.serializer()
            )
            val envelope = ProtocolCodec.json.decodeFromString(RawWireEnvelope.serializer(), rawEnv)
            module.handle(envelope)

            assertTrue(
                "MacRemoteDesktopModule must restart decoder when active status arrives after prior error",
                secondCallLatch.await(3, TimeUnit.SECONDS)
            )
        } finally {
            module.detachSurface()
            surface.release()
            surfaceTexture.release()
        }

        // Swift wire parity: HostProfileSyncPayload with `priority`
        val swiftProfileJson = """{"deviceId":"mac-1","friendlyLabel":"Desk Mac","priority":7}"""
        val decodedProfile = ProtocolCodec.json.decodeFromString(HostProfileSyncPayload.serializer(), swiftProfileJson)
        assertEquals(7, decodedProfile.priority)
        assertEquals(7, decodedProfile.effectivePriority)

        val androidProfileJson = """{"deviceId":"mac-2","friendlyLabel":"Air","connectionPriority":3}"""
        val decodedFallback = ProtocolCodec.json.decodeFromString(HostProfileSyncPayload.serializer(), androidProfileJson)
        assertEquals(3, decodedFallback.effectivePriority)

        // Swift wire parity: ProximityHandoffConfirmPayload with `transferSessionId`
        val swiftConfirmJson = """{"handoffId":"ho-42","accepted":true,"transferSessionId":"swift-xfer-99"}"""
        val decodedConfirm = ProtocolCodec.json.decodeFromString(ProximityHandoffConfirmPayload.serializer(), swiftConfirmJson)
        assertEquals("swift-xfer-99", decodedConfirm.transferSessionId)
        assertEquals("swift-xfer-99", decodedConfirm.effectiveTransferId)

        var handoffExecuted = false
        val bleEngine = BleProximityEngine(
            context = context,
            localFingerprintProvider = { "A".repeat(64) },
            pairedPeersProvider = { emptyList() },
            activePayloadProvider = { ProximityHandoffPayloadDescriptor(kind = "file", summaryTitle = "Photo.jpg") },
            router = router,
            onExecuteWifiHandoff = { _, _ -> handoffExecuted = true }
        )
        val confirmEnv = ProtocolCodec.json.decodeFromString(
            RawWireEnvelope.serializer(),
            """{"v":2,"type":"proximity_handoff_confirm","id":"env-1","ts":1700000000,"deviceId":"mac-1","payload":$swiftConfirmJson}"""
        )
        bleEngine.handle(confirmEnv)
        assertTrue("Accepted confirm with Swift transferSessionId must execute Wi-Fi handoff", handoffExecuted)
        assertEquals("swift-xfer-99", bleEngine.lastConfirmedTransferId)
    }

    // -------------------------------------------------------------------------
    // 4. AndroidManifest.xml deduplication & separate dl2:// intent-filter
    // -------------------------------------------------------------------------

    @Test
    fun androidManifest_hasSingleNotificationListenerSingleClipboardTileAndDedicatedDl2Filter() {
        val manifestFile = listOf(
            File("src/main/AndroidManifest.xml"),
            File("app/src/main/AndroidManifest.xml"),
            File("android/app/src/main/AndroidManifest.xml"),
            File("../android/app/src/main/AndroidManifest.xml")
        ).firstOrNull { it.exists() }
        assertNotNull("Could not locate AndroidManifest.xml from ${File(".").absolutePath}", manifestFile)

        val dbf = DocumentBuilderFactory.newInstance().apply { isNamespaceAware = true }
        val doc = dbf.newDocumentBuilder().parse(manifestFile!!)
        val androidNs = "http://schemas.android.com/apk/res/android"

        // 1. Exactly 1 NotificationListenerService
        val services = doc.getElementsByTagName("service")
        var notifListenerCount = 0
        var legacyClipboardTileCount = 0
        var sendClipboardTileCount = 0

        for (i in 0 until services.length) {
            val svc = services.item(i) as Element
            val svcName = svc.getAttributeNS(androidNs, "name")
            if (svcName.endsWith("DroidLinkClipboardTileService")) legacyClipboardTileCount++
            if (svcName.endsWith("SendClipboardTileService")) sendClipboardTileCount++

            val actions = svc.getElementsByTagName("action")
            for (j in 0 until actions.length) {
                val actionEl = actions.item(j) as Element
                if (actionEl.getAttributeNS(androidNs, "name") == "android.service.notification.NotificationListenerService") {
                    notifListenerCount++
                }
            }
        }
        assertEquals("Exactly 1 NotificationListenerService must be declared", 1, notifListenerCount)
        assertEquals("Duplicate DroidLinkClipboardTileService must be removed", 0, legacyClipboardTileCount)
        assertEquals("SendClipboardTileService must be declared exactly once", 1, sendClipboardTileCount)

        // 2. MainActivity has dedicated dl2 intent-filter without host="pair"
        val activities = doc.getElementsByTagName("activity")
        var foundValidDl2Filter = false
        for (i in 0 until activities.length) {
            val act = activities.item(i) as Element
            val actName = act.getAttributeNS(androidNs, "name")
            if (actName == ".ui.MainActivity" || actName == "com.macconnect.app.ui.MainActivity") {
                val filters = act.getElementsByTagName("intent-filter")
                for (f in 0 until filters.length) {
                    val filterEl = filters.item(f) as Element
                    val dataNodes = filterEl.getElementsByTagName("data")
                    var hasDl2Scheme = false
                    var hasPairHost = false
                    for (d in 0 until dataNodes.length) {
                        val dataEl = dataNodes.item(d) as Element
                        if (dataEl.getAttributeNS(androidNs, "scheme") == "dl2") {
                            hasDl2Scheme = true
                        }
                        if (dataEl.getAttributeNS(androidNs, "host") == "pair") {
                            hasPairHost = true
                        }
                    }
                    if (hasDl2Scheme) {
                        assertFalse("dl2 intent-filter must NOT specify android:host=\"pair\"", hasPairHost)
                        foundValidDl2Filter = true
                    }
                }
            }
        }
        assertTrue("MainActivity must declare a dedicated intent-filter for scheme=\"dl2\"", foundValidDl2Filter)
    }

    // -------------------------------------------------------------------------
    // 5. Preserve LanStrictModeGuard CGNAT invariant
    // -------------------------------------------------------------------------

    @Test
    fun lanStrictModeGuard_cgnatInvariantPreserved() {
        assertFalse(LanStrictModeGuard.isHostAllowedInStrictLan("100.64.0.9"))
    }
}
