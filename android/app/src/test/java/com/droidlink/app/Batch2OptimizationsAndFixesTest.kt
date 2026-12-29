package com.droidlink.app

import android.bluetooth.le.AdvertiseSettings
import android.bluetooth.le.ScanSettings
import android.content.ClipDescription
import android.os.PersistableBundle
import androidx.test.core.app.ApplicationProvider
import com.droidlink.app.audio.EventDrivenPlayoutSignal
import com.droidlink.app.communication.DualSimSelector
import com.droidlink.app.communication.NotificationActionClassifier
import com.droidlink.app.communication.SimSlotDescriptor
import com.droidlink.app.connection.AutoReconnectEngine
import com.droidlink.app.control.MediaAndRemoteModule
import com.droidlink.app.pairing.DeviceTrustStore
import com.droidlink.app.pairing.PairedMacRecord
import com.droidlink.app.protocol.CompactQRPayload
import com.droidlink.app.protocol.DroidLinkCapabilities
import com.droidlink.app.protocol.DroidLinkPairingInvitation
import com.droidlink.app.protocol.DroidLinkTransportRouter
import com.droidlink.app.protocol.NotificationActionItem
import com.droidlink.app.proximity.BlePowerMode
import com.droidlink.app.proximity.BleProximityEngine
import com.droidlink.app.proximity.DroidLinkBleSpec
import com.droidlink.app.proximity.MultiPeerBleRotationScheduler
import com.droidlink.app.proximity.ProximityHandoffPayloadDescriptor
import com.droidlink.app.proximity.ProximityPeerCandidate
import com.droidlink.app.system.BatteryChangeDebouncer
import com.droidlink.app.transfer.ClipboardSensitiveFilter
import com.droidlink.app.transfer.FileAndFolderSyncModule
import com.droidlink.app.transfer.ScreenshotAutoPushModule
import com.macconnect.app.network.DiscoveryMonitor
import com.macconnect.app.network.DiscoveryState
import com.macconnect.app.network.PeerSessionManager
import com.macconnect.app.security.IdentityStore
import com.macconnect.app.service.MacConnectRepository
import com.macconnect.app.sync.ClipboardBridge
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.serialization.KSerializer
import org.junit.Assert.assertArrayEquals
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
class Batch2OptimizationsAndFixesTest {

    private val noopRouter = object : DroidLinkTransportRouter {
        override val localDeviceId: String = "android-test-device"
        override suspend fun <T> send(
            type: String,
            payload: T,
            serializer: KSerializer<T>,
            targetDeviceId: String?
        ) = Unit
    }

    // =========================================================================
    // [OPT-1] & [FIX-1] BLE Power Modes, 900s Rotation, LocalName & Multi-Peer
    // =========================================================================

    @Test
    fun `OPT-1 BLE power modes never use 24-7 LOW_LATENCY or TX_POWER_HIGH when idle or screen-off`() {
        assertEquals(900L, DroidLinkBleSpec.ROTATION_WINDOW_SECONDS)
        assertEquals(20_000L, DroidLinkBleSpec.HIGH_FREQ_BOOST_DURATION_MS)

        assertEquals(ScanSettings.SCAN_MODE_LOW_POWER, BlePowerMode.SCREEN_OFF_LOW_POWER.scanMode)
        assertEquals(AdvertiseSettings.ADVERTISE_MODE_LOW_POWER, BlePowerMode.SCREEN_OFF_LOW_POWER.advertiseMode)
        assertEquals(AdvertiseSettings.ADVERTISE_TX_POWER_ULTRA_LOW, BlePowerMode.SCREEN_OFF_LOW_POWER.txPowerLevel)

        assertEquals(ScanSettings.SCAN_MODE_BALANCED, BlePowerMode.IDLE_BALANCED.scanMode)
        assertEquals(AdvertiseSettings.ADVERTISE_MODE_LOW_POWER, BlePowerMode.IDLE_BALANCED.advertiseMode)
        assertEquals(AdvertiseSettings.ADVERTISE_TX_POWER_LOW, BlePowerMode.IDLE_BALANCED.txPowerLevel)

        assertEquals(ScanSettings.SCAN_MODE_LOW_LATENCY, BlePowerMode.BOOST_LOW_LATENCY.scanMode)
        assertEquals(AdvertiseSettings.ADVERTISE_TX_POWER_MEDIUM, BlePowerMode.BOOST_LOW_LATENCY.txPowerLevel)
        assertTrue(BlePowerMode.BOOST_LOW_LATENCY.txPowerLevel != AdvertiseSettings.ADVERTISE_TX_POWER_HIGH)
    }

    @Test
    fun `FIX-1 BLE parses compact DL 22-char Base64URL and legacy DL2 32-hex LocalName beacons and rotates peers`() {
        val fpAndroid = "11".repeat(32)
        val fpMacA = "22".repeat(32)
        val fpMacB = "33".repeat(32)
        val epoch = 1_750_000_000L

        val payload = DroidLinkBleSpec.generateEphemeralPayload(fpAndroid, fpMacA, epoch)
        val compactName = DroidLinkBleSpec.encodeCompactLocalName(payload)
        assertTrue("Expected compact DL: prefix, got $compactName", compactName.startsWith("DL:"))
        assertEquals(25, compactName.length) // "DL:" + 22 base64url chars

        val decodedCompact = DroidLinkBleSpec.decodeLocalName(compactName)
        assertNotNull(decodedCompact)
        assertArrayEquals(payload, decodedCompact)

        val legacyHexName = "DL2:${DroidLinkBleSpec.toHex(payload)}"
        val decodedLegacy = DroidLinkBleSpec.decodeLocalName(legacyHexName)
        assertNotNull(decodedLegacy)
        assertArrayEquals(payload, decodedLegacy)

        // extractPayload falls back to LocalName when ServiceData is null (macOS CoreBluetooth)
        val viaLocalName = DroidLinkBleSpec.extractPayload(serviceData = null, localName = compactName)
        assertArrayEquals(payload, viaLocalName)

        // Multi-peer round-robin rotation scheduler cycles deterministically across all paired peers
        val scheduler = MultiPeerBleRotationScheduler()
        val peers = listOf(
            ProximityPeerCandidate("mac-a", "MacBook Pro", fpMacA),
            ProximityPeerCandidate("mac-b", "Mac Studio", fpMacB)
        )
        assertEquals("mac-a", scheduler.nextPeer(peers)?.deviceId)
        assertEquals("mac-b", scheduler.nextPeer(peers)?.deviceId)
        assertEquals("mac-a", scheduler.nextPeer(peers)?.deviceId)
    }

    @Test
    fun `OPT-1 BleProximityEngine keeps pruneJob dormant until verified peer sample arrives`() {
        val ctx = ApplicationProvider.getApplicationContext<android.content.Context>()
        val fpLocal = "AA".repeat(32)
        val fpPeer = "BB".repeat(32)
        val engine = BleProximityEngine(
            context = ctx,
            localFingerprintProvider = { fpLocal },
            pairedPeersProvider = { listOf(ProximityPeerCandidate("mac-1", "MacBook", fpPeer)) },
            activePayloadProvider = { ProximityHandoffPayloadDescriptor(kind = "clipboard", summaryTitle = "Test") },
            router = noopRouter,
            onExecuteWifiHandoff = { _, _ -> }
        )

        // Before any peer is observed, pruneJob must stay dormant (zero idle wakeups)
        assertFalse(engine.isPruneJobActive())

        // Screen off demotes to LOW_POWER; boost promotes cleanly
        engine.setScreenOn(false)
        assertEquals(BlePowerMode.SCREEN_OFF_LOW_POWER, engine.powerMode.value)
        engine.setScreenOn(true)
        assertEquals(BlePowerMode.IDLE_BALANCED, engine.powerMode.value)

        // Feed verified beacon via LocalName -> activates pruneJob cleanly
        val nowMs = System.currentTimeMillis()
        val nowSec = nowMs / 1_000L
        val beacon = DroidLinkBleSpec.generateEphemeralPayload(fpPeer, fpLocal, nowSec)
        val compactName = DroidLinkBleSpec.encodeCompactLocalName(beacon)
        assertTrue(engine.processIncomingScanPayload(serviceData = null, localName = compactName, rssiDbm = -58, nowMs = nowMs))
        assertTrue(engine.isPruneJobActive())

        engine.stop()
        assertFalse(engine.isPruneJobActive())
    }

    // =========================================================================
    // [OPT-3] Event-Driven MediaAndRemoteModule (Zero 1.5s Polling)
    // =========================================================================

    @Test
    fun `OPT-3 MediaAndRemoteModule observes strictly while connected and detaches on disconnect`() {
        val ctx = ApplicationProvider.getApplicationContext<android.content.Context>()
        val media = MediaAndRemoteModule(ctx, noopRouter)

        assertFalse(media.isObserving)
        media.onConnectionStateChanged(connected = true)
        assertTrue(media.isObserving)
        media.onConnectionStateChanged(connected = false)
        assertFalse(media.isObserving)
    }

    // =========================================================================
    // [OPT-4] DiscoveryMonitor Burst / Connected-Silent / Screen-Off Pause
    // =========================================================================

    @Test
    fun `OPT-4 DiscoveryMonitor silences broadcasts when connected and pauses on screen off`() {
        val ctx = ApplicationProvider.getApplicationContext<android.content.Context>()
        val monitor = DiscoveryMonitor(
            context = ctx,
            localDeviceId = "android-1",
            localCertificateFingerprint = "AA".repeat(32),
            onPeersUpdated = {}
        )

        assertEquals(15_000L, DiscoveryMonitor.BURST_DURATION_MS)
        monitor.onConnectionStateChanged(connected = true)
        assertEquals(DiscoveryState.CONNECTED_SILENT, monitor.currentState)

        monitor.setScreenOn(screenOn = false)
        assertEquals(DiscoveryState.SCREEN_OFF_PAUSED, monitor.currentState)

        monitor.setScreenOn(screenOn = true)
        assertEquals(DiscoveryState.CONNECTED_SILENT, monitor.currentState)
        monitor.stop()
    }

    // =========================================================================
    // [OPT-6] Backoff Schedule, Battery Debouncer, MediaStore Gating, Heartbeat
    // =========================================================================

    @Test
    fun `OPT-6 backoff schedule matches 2s-4s-8s-20s-60s and PeerSessionManager supports 40s-100s idle heartbeat`() {
        assertArrayEquals(longArrayOf(2L, 4L, 8L, 20L, 60L), AutoReconnectEngine.BACKOFF_SCHEDULE_SECONDS)
        assertArrayEquals(longArrayOf(2_000L, 4_000L, 8_000L, 20_000L, 60_000L), MacConnectRepository.RECONNECT_BACKOFF_MS)

        val identityStore = IdentityStore.createEphemeralForTest("Pixel-Batch2")
        val sessionManager = PeerSessionManager(identityStore)
        assertEquals(10_000L, sessionManager.pingIntervalMs)
        assertEquals(28_000L, sessionManager.pongTimeoutMs)

        sessionManager.updateHeartbeatPolicy(
            intervalMs = PeerSessionManager.IDLE_PING_INTERVAL_MS,
            timeoutMs = PeerSessionManager.IDLE_PONG_TIMEOUT_MS
        )
        assertEquals(40_000L, sessionManager.pingIntervalMs)
        assertEquals(100_000L, sessionManager.pongTimeoutMs)
        sessionManager.stop()
    }

    @Test
    fun `OPT-6 BatteryChangeDebouncer emits strictly on percent, charging, or power-save transitions`() {
        val debouncer = BatteryChangeDebouncer()
        assertTrue(debouncer.shouldEmit(levelPercent = 82, isCharging = false, isPowerSave = false))
        // Temperature/voltage jitter at identical level & charging state must be dropped
        assertFalse(debouncer.shouldEmit(levelPercent = 82, isCharging = false, isPowerSave = false))
        // Level drop emits
        assertTrue(debouncer.shouldEmit(levelPercent = 81, isCharging = false, isPowerSave = false))
        // Plugged in emits
        assertTrue(debouncer.shouldEmit(levelPercent = 81, isCharging = true, isPowerSave = false))
        // Power save toggle emits
        assertTrue(debouncer.shouldEmit(levelPercent = 81, isCharging = true, isPowerSave = true))
    }

    @Test
    fun `OPT-6 ScreenshotAutoPushModule and FileAndFolderSyncModule gate MediaStore observers when disconnected`() {
        val ctx = ApplicationProvider.getApplicationContext<android.content.Context>()
        val screenshot = ScreenshotAutoPushModule(ctx, noopRouter)
        val fileSync = FileAndFolderSyncModule(ctx, noopRouter, macHostProvider = { null })

        assertFalse(screenshot.isObserverRegistered)
        assertFalse(fileSync.isMediaObserverRegistered)

        screenshot.onConnectionStateChanged(connected = true)
        assertTrue(screenshot.isObserverRegistered)
        screenshot.onConnectionStateChanged(connected = false)
        assertFalse(screenshot.isObserverRegistered)

        fileSync.onConnectionStateChanged(connected = true)
        assertTrue(fileSync.isMediaObserverRegistered)
        fileSync.onConnectionStateChanged(connected = false)
        assertFalse(fileSync.isMediaObserverRegistered)
    }

    // =========================================================================
    // [OPT-7] Event-Driven ReverseAudioPlayer Playout Signal (Zero 250Hz Spin)
    // =========================================================================

    @Test
    fun `OPT-7 EventDrivenPlayoutSignal suspends idle when empty and wakes immediately on packet arrival`() = runBlocking {
        val signal = EventDrivenPlayoutSignal()

        // Must remain suspended (no busy loop) when empty
        val timedOut = withTimeoutOrNull(40L) {
            signal.awaitPacketAvailable()
            true
        }
        assertNull("Signal must stay suspended with zero spin when no packet arrives", timedOut)

        // Wakes immediately upon packet arrival
        val waiter = async {
            signal.awaitPacketAvailable()
            true
        }
        delay(10L)
        signal.notifyPacketAvailable()
        assertEquals(true, withTimeoutOrNull(200L) { waiter.await() })
    }

    // =========================================================================
    // [FIX-2] Unified dl2:// + Legacy Pairing & Dual Trust Store Sync
    // =========================================================================

    @Test
    fun `FIX-2 DroidLinkPairingInvitation parses dl2 compact QR and legacy droidlink URIs identically`() {
        val fp = "AB".repeat(32)
        val compact = CompactQRPayload(
            v = 2,
            id = "mac-studio-01",
            n = "Mac Studio",
            h = listOf("192.168.1.44", "100.64.0.9"),
            p = 47921,
            fp = fp,
            t = "tok987654"
        )
        val dl2Uri = compact.encodeURI()
        val parsedCompact = DroidLinkPairingInvitation.parse(dl2Uri)
        assertNotNull(parsedCompact)
        assertEquals("mac-studio-01", parsedCompact!!.deviceId)
        assertEquals("Mac Studio", parsedCompact.deviceName)
        assertEquals("192.168.1.44", parsedCompact.primaryHost)
        assertEquals(47921, parsedCompact.wsPort)
        assertEquals(fp, parsedCompact.certFingerprint)
        assertEquals("tok987654", parsedCompact.pairingToken)

        val legacyUri = "droidlink://pair?d=mac-air&n=MacBook%20Air&i=192.168.1.50&p=47921&x=47922&f=$fp&t=pin123456"
        val parsedLegacy = DroidLinkPairingInvitation.parse(legacyUri)
        assertNotNull(parsedLegacy)
        assertEquals("mac-air", parsedLegacy!!.deviceId)
        assertEquals("192.168.1.50", parsedLegacy.primaryHost)
        assertEquals("pin123456", parsedLegacy.pairingToken)

        // DeviceTrustStore clearAll removes all records atomically
        val ctx = ApplicationProvider.getApplicationContext<android.content.Context>()
        val trustStore = DeviceTrustStore(ctx)
        trustStore.upsertPairedDevice(
            PairedMacRecord(
                deviceId = "mac-1",
                deviceName = "Mac",
                deviceModel = "Mac15,3",
                certFingerprint = fp,
                certPem = ""
            )
        )
        assertEquals(1, trustStore.pairedDevices.value.size)
        trustStore.clearAll()
        assertTrue(trustStore.pairedDevices.value.isEmpty())
    }

    // =========================================================================
    // [FIX-5] Clipboard Listener Deduplication & EXTRA_IS_SENSITIVE Filtering
    // =========================================================================

    @Test
    fun `FIX-5 ClipboardSensitiveFilter blocks EXTRA_IS_SENSITIVE and ClipboardBridge deduplicates listener`() {
        val sensitiveExtras = PersistableBundle().apply {
            putBoolean(ClipDescription.EXTRA_IS_SENSITIVE, true)
        }
        val sensitiveDesc = ClipDescription("1Password Secret", arrayOf("text/plain")).apply {
            extras = sensitiveExtras
        }
        assertTrue(ClipboardSensitiveFilter.isSensitiveClip(sensitiveDesc))

        val normalDesc = ClipDescription("Copied Note", arrayOf("text/plain"))
        assertFalse(ClipboardSensitiveFilter.isSensitiveClip(normalDesc))

        val ctx = ApplicationProvider.getApplicationContext<android.content.Context>()
        val bridge = ClipboardBridge(context = ctx, onSendClipboard = {}, registerPrimaryClipListener = true)
        assertTrue(bridge.isPrimaryListenerAttached)
        bridge.setListenerDelegatedToV2(true)
        assertFalse("Delegated V1 ClipboardBridge must detach duplicate listener", bridge.isPrimaryListenerAttached)
        bridge.detachPrimaryListener()
    }

    // =========================================================================
    // [FIX-6] Rich Inline Notification Actions & Dual-SIM Selection
    // =========================================================================

    @Test
    fun `FIX-6 NotificationActionClassifier and DualSimSelector resolve actions and dual-SIM slots`() {
        assertEquals(
            NotificationActionClassifier.SEMANTIC_REPLY,
            NotificationActionClassifier.classify("Reply", hasRemoteInput = true)
        )
        assertEquals(
            NotificationActionClassifier.SEMANTIC_MARK_READ,
            NotificationActionClassifier.classify("Mark as read", hasRemoteInput = false)
        )
        assertEquals(
            NotificationActionClassifier.SEMANTIC_ARCHIVE,
            NotificationActionClassifier.classify("Archive", hasRemoteInput = false)
        )

        val actions = listOf(
            NotificationActionItem(id = "act_0", title = "Mark as read", isReply = false),
            NotificationActionItem(id = "act_1", title = "Archive", isReply = false),
            NotificationActionItem(id = "act_2", title = "Reply", isReply = true)
        )
        assertEquals(0, NotificationActionClassifier.resolveActionIndex(actions, "mark_read"))
        assertEquals(1, NotificationActionClassifier.resolveActionIndex(actions, "archive"))
        assertEquals(2, NotificationActionClassifier.resolveActionIndex(actions, "reply"))

        val sims = listOf(
            SimSlotDescriptor(slotIndex = 0, subscriptionId = 101),
            SimSlotDescriptor(slotIndex = 1, subscriptionId = 202)
        )
        assertEquals(101, DualSimSelector.resolveSubscriptionId(sims, requestedSimSlot = 0))
        assertEquals(202, DualSimSelector.resolveSubscriptionId(sims, requestedSimSlot = 1))
        assertEquals(202, DualSimSelector.resolveSubscriptionId(sims, requestedSimSlot = 202))
        assertEquals(101, DualSimSelector.resolveSubscriptionId(sims, requestedSimSlot = 99))
        assertTrue(DroidLinkCapabilities.ECO_POWER_FSM_V3 in DroidLinkCapabilities.defaultFullV3)
    }
}
