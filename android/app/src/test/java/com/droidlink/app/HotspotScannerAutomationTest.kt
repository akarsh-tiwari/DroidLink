// Built with DroidLink by Vaibhav Tripathi.
package com.droidlink.app

import android.graphics.Bitmap
import android.graphics.Color
import androidx.test.core.app.ApplicationProvider
import com.droidlink.app.automation.BatteryAlertAutomationGuard
import com.droidlink.app.automation.BatteryAutomationAlertKind
import com.droidlink.app.automation.ConferenceDndAction
import com.droidlink.app.automation.ConferenceDndAutomationStateMachine
import com.droidlink.app.automation.ContextAutomationEngine
import com.droidlink.app.protocol.AutomationTriggerPayload
import com.droidlink.app.protocol.CallStatePayload
import com.droidlink.app.protocol.DroidLinkTransportRouter
import com.droidlink.app.protocol.HotspotRequestPayload
import com.droidlink.app.protocol.MessageTypes
import com.droidlink.app.protocol.ProtocolCodec
import com.droidlink.app.proximity.CellularNetworkType
import com.droidlink.app.proximity.EphemeralHotspotCredentials
import com.droidlink.app.proximity.InstantHotspotBleCodec
import com.droidlink.app.proximity.InstantHotspotController
import com.droidlink.app.proximity.InstantHotspotTelemetry
import com.droidlink.app.scanner.DocumentPdfLayout
import com.droidlink.app.scanner.DocumentQuad
import com.droidlink.app.scanner.DocumentScanProcessor
import com.droidlink.app.scanner.NormalizedPoint
import com.droidlink.app.scanner.PageDimension
import com.droidlink.app.scanner.ScanFilterMode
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
import java.io.File

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], application = android.app.Application::class)
@ConscryptMode(ConscryptMode.Mode.OFF)
class HotspotScannerAutomationTest {

    private class RecordingRouter : DroidLinkTransportRouter {
        override val localDeviceId: String = "android-batch6b-test"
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

    // MARK: - [FEAT-6] BLE Instant Hotspot GATT Codec & Controller

    @Test
    fun instantHotspotBleCodecRoundTripsTelemetryCredentialsCommandsAndRejectsTampering() {
        val phoneFp = "A".repeat(64)
        val macFp = "B".repeat(64)
        val fixedNonce = byteArrayOf(1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12)

        val telemetry = InstantHotspotTelemetry(
            networkType = CellularNetworkType.NR_5G,
            signalBars = 4,
            batteryPercent = 91,
            hotspotActive = true,
            supports5Ghz = true,
            epochSeconds = 1_760_000_000L
        )
        val encryptedTelemetry = InstantHotspotBleCodec.encryptTelemetry(
            telemetry = telemetry,
            localFingerprint = phoneFp,
            peerFingerprint = macFp,
            nonce = fixedNonce
        )
        val decryptedTelemetry = InstantHotspotBleCodec.decryptTelemetry(
            packet = encryptedTelemetry,
            localFingerprint = macFp,
            peerFingerprint = phoneFp
        )
        assertEquals(telemetry, decryptedTelemetry)

        // Tamper a single byte -> AES-256-GCM authentication must fail
        val tampered = encryptedTelemetry.copyOf().apply { this[size - 2] = (this[size - 2].toInt() xor 0x55).toByte() }
        assertNull(InstantHotspotBleCodec.decryptTelemetry(tampered, macFp, phoneFp))

        // Wrong peer fingerprint -> must fail
        assertNull(InstantHotspotBleCodec.decryptTelemetry(encryptedTelemetry, macFp, "C".repeat(64)))

        val creds = EphemeralHotspotCredentials(
            ssid = "DroidLink-5G-Test",
            passphrase = "ephemeral-pass-8821",
            band = "5GHz",
            epochSeconds = 1_760_000_123L
        )
        val encryptedCreds = InstantHotspotBleCodec.encryptCredentials(creds, phoneFp, macFp, fixedNonce)
        assertEquals(creds, InstantHotspotBleCodec.decryptCredentials(encryptedCreds, macFp, phoneFp))

        val encCmd = InstantHotspotBleCodec.encryptCommand("enable", prefer5Ghz = true, macFp, phoneFp, fixedNonce)
        val decCmd = InstantHotspotBleCodec.decryptCommand(encCmd, phoneFp, macFp)
        assertEquals("enable" to true, decCmd)
    }

    @Test
    fun instantHotspotControllerHandlesStatusAndDisableRequestsWithoutCrashing() = runBlocking {
        val context = ApplicationProvider.getApplicationContext<android.app.Application>()
        val router = RecordingRouter()
        val controller = InstantHotspotController(
            context = context,
            localFingerprintProvider = { "D".repeat(64) },
            pairedPeersProvider = { emptyList() },
            router = router
        )

        val status = controller.handleHotspotRequest(
            HotspotRequestPayload(requestId = "req-1", action = "status"),
            requesterDeviceId = "mac-1"
        )
        assertEquals("req-1", status.requestId)
        assertFalse(status.enabled)

        val disabled = controller.handleHotspotRequest(
            HotspotRequestPayload(requestId = "req-2", action = "disable"),
            requesterDeviceId = "mac-1"
        )
        assertEquals("req-2", disabled.requestId)
        assertFalse(disabled.enabled)
    }

    // MARK: - [FEAT-7] Document Scanner Quad Perspective & Multi-Page PDF Assembly

    @Test
    fun documentQuadOrdersCornersValidatesAreaAndDetectsBrightSheetInLuma() {
        val unordered = listOf(
            NormalizedPoint(0.85f, 0.85f),
            NormalizedPoint(0.15f, 0.12f),
            NormalizedPoint(0.14f, 0.84f),
            NormalizedPoint(0.86f, 0.13f)
        )
        val quad = DocumentQuad.fromUnorderedPoints(unordered)
        assertTrue(quad.isValidDocumentQuad(minAreaFraction = 0.25f))
        assertTrue(quad.topLeft.x < quad.topRight.x)
        assertTrue(quad.topLeft.y < quad.bottomLeft.y)
        assertTrue(quad.areaFraction() > 0.45f)

        // Synthetic 100x100 dark desk with bright paper rectangle from (20,15)..(80,85)
        val w = 100
        val h = 100
        val luma = ByteArray(w * h) { 25.toByte() }
        for (y in 15..85) {
            for (x in 20..80) {
                luma[y * w + x] = 235.toByte()
            }
        }
        val detected = DocumentScanProcessor.detectDocumentQuad(luma, w, h)
        assertTrue(detected.isValidDocumentQuad())
        assertTrue(detected.topLeft.x in 0.15f..0.28f)
        assertTrue(detected.topLeft.y in 0.10f..0.22f)
        assertTrue(detected.bottomRight.x in 0.72f..0.86f)
        assertTrue(detected.bottomRight.y in 0.78f..0.90f)
    }

    @Test
    fun multiPagePdfLayoutAndAssemblyProduceValidMetadataAndSha256() {
        val specs = DocumentPdfLayout.computePageSpecs(
            listOf(
                PageDimension(1200, 1600), // portrait -> A4 portrait (595x842)
                PageDimension(1920, 1080)  // landscape -> A4 landscape (842x595)
            )
        )
        assertEquals(2, specs.size)
        assertEquals(DocumentPdfLayout.A4_SHORT_PT, specs[0].pageWidthPt)
        assertEquals(DocumentPdfLayout.A4_LONG_PT, specs[0].pageHeightPt)
        assertEquals(DocumentPdfLayout.A4_LONG_PT, specs[1].pageWidthPt)
        assertEquals(DocumentPdfLayout.A4_SHORT_PT, specs[1].pageHeightPt)

        val p1 = Bitmap.createBitmap(240, 320, Bitmap.Config.ARGB_8888).apply { eraseColor(Color.WHITE) }
        val p2 = Bitmap.createBitmap(320, 240, Bitmap.Config.ARGB_8888).apply { eraseColor(Color.LTGRAY) }
        val cropped = DocumentScanProcessor.perspectiveCropBitmap(p1, DocumentQuad.defaultDocumentFrame(), 200, 280)
        val enhanced = DocumentScanProcessor.enhanceDocumentBitmap(cropped, ScanFilterMode.CRISP_GRAYSCALE)
        assertEquals(200, enhanced.width)
        assertEquals(280, enhanced.height)

        val context = ApplicationProvider.getApplicationContext<android.app.Application>()
        val outFile = File(context.cacheDir, "test_multipage_scan.pdf")
        val artifact = DocumentScanProcessor.assembleMultiPagePdf(listOf(enhanced, p2), outFile)
        assertEquals(2, artifact.pageCount)
        assertEquals("application/pdf", artifact.mimeType)
        assertEquals(64, artifact.sha256Hex.length)
        assertEquals(2, artifact.pageSpecs.size)
        assertTrue(outFile.exists())
        outFile.delete()
    }

    // MARK: - [FEAT-15] Context-Aware Automation (Conference DND, Call Trigger & OPT-6 Battery Alerts)

    @Test
    fun conferenceDndStateMachinePreservesManualUserDndAndRestoresOnlyWhenEnabledByDroidLink() {
        val sm = ConferenceDndAutomationStateMachine()

        // User already has DND ON -> conference start/end must be NO_OP
        assertEquals(ConferenceDndAction.NO_OP, sm.onConferenceStarted(androidDndAlreadyActive = true))
        assertFalse(sm.dndEnabledByDroidLink)
        assertEquals(ConferenceDndAction.NO_OP, sm.onConferenceEnded())

        // User has DND OFF -> conference start enables DND, end restores normal
        assertEquals(ConferenceDndAction.ENABLE_DND, sm.onConferenceStarted(androidDndAlreadyActive = false))
        assertTrue(sm.dndEnabledByDroidLink)
        assertEquals(ConferenceDndAction.NO_OP, sm.onConferenceStarted(androidDndAlreadyActive = true))
        assertEquals(ConferenceDndAction.RESTORE_NORMAL, sm.onConferenceEnded())
        assertFalse(sm.dndEnabledByDroidLink)
    }

    @Test
    fun batteryAlertAutomationGuardDeduplicatesLowAndFullAlertsWithHysteresis() {
        val guard = BatteryAlertAutomationGuard()

        assertNull(guard.evaluate(levelPercent = 20, isCharging = false))
        val low = guard.evaluate(levelPercent = 19, isCharging = false)
        assertNotNull(low)
        assertEquals(BatteryAutomationAlertKind.LOW_BATTERY, low?.kind)
        assertEquals(19, low?.levelPercent)

        // Duplicate 19% or dropping to 17% in same discharge cycle must NOT re-fire
        assertNull(guard.evaluate(levelPercent = 19, isCharging = false))
        assertNull(guard.evaluate(levelPercent = 17, isCharging = false))

        // Charging to 100% fires FULLY_CHARGED once, then deduplicates
        val full = guard.evaluate(levelPercent = 100, isCharging = true)
        assertNotNull(full)
        assertEquals(BatteryAutomationAlertKind.FULLY_CHARGED, full?.kind)
        assertNull(guard.evaluate(levelPercent = 100, isCharging = true))

        // After unplugging and dropping below 20% again in a fresh cycle, LOW_BATTERY fires again
        assertNull(guard.evaluate(levelPercent = 80, isCharging = false))
        val lowNextCycle = guard.evaluate(levelPercent = 18, isCharging = false)
        assertEquals(BatteryAutomationAlertKind.LOW_BATTERY, lowNextCycle?.kind)
    }

    @Test
    fun contextAutomationEngineExecutesConferenceDndRuleAndEmitsCallTriggers() {
        val context = ApplicationProvider.getApplicationContext<android.app.Application>()
        val router = RecordingRouter()
        var dndActive = false
        val dndCalls = mutableListOf<Pair<Boolean, String>>()

        val engine = ContextAutomationEngine(
            context = context,
            router = router,
            isAndroidDndActiveProvider = { dndActive },
            onApplyDnd = { enabled, mode ->
                dndActive = enabled
                dndCalls.add(enabled to mode)
                true
            }
        )

        val startRes = engine.handleAutomationTrigger(
            AutomationTriggerPayload(
                triggerId = "t1",
                ruleId = ContextAutomationEngine.RULE_MAC_CONFERENCE_DND,
                eventKind = ContextAutomationEngine.EVENT_CONFERENCE_STARTED,
                parameters = mapOf("appName" to "Zoom", "mode" to "priority")
            )
        )
        assertTrue(startRes.executed)
        assertTrue(dndActive)
        assertEquals(listOf(true to "priority"), dndCalls)

        val endRes = engine.handleAutomationTrigger(
            AutomationTriggerPayload(
                triggerId = "t2",
                ruleId = ContextAutomationEngine.RULE_MAC_CONFERENCE_DND,
                eventKind = ContextAutomationEngine.EVENT_CONFERENCE_ENDED
            )
        )
        assertTrue(endRes.executed)
        assertFalse(dndActive)
        assertEquals(listOf(true to "priority", false to "off"), dndCalls)

        // Call ringing/idle triggers
        engine.onCallStateObserved(
            CallStatePayload(callId = "call-99", state = "ringing", phoneNumber = "+15550199", isIncoming = true)
        )
        engine.onCallStateObserved(
            CallStatePayload(callId = "call-99", state = "idle", phoneNumber = "+15550199", isIncoming = false)
        )
        // Allow brief IO dispatch
        Thread.sleep(150)
        val types = synchronized(router.sentFrames) { router.sentFrames.map { it.first } }
        assertTrue(types.contains(MessageTypes.AUTOMATION_TRIGGER))
    }
}
