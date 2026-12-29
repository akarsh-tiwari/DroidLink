// Built with DroidLink by Vaibhav Tripathi.
package com.droidlink.app

import android.app.Application
import androidx.test.core.app.ApplicationProvider
import com.droidlink.app.input.DictationChunkDiff
import com.droidlink.app.input.DictationSenderStatus
import com.droidlink.app.input.DictationTextSanitizer
import com.droidlink.app.input.VoiceDictationSender
import com.droidlink.app.protocol.DroidLinkTransportRouter
import com.droidlink.app.protocol.MessageTypes
import com.droidlink.app.protocol.ProtocolCodec
import com.droidlink.app.protocol.WebcamControlStatePayload
import com.droidlink.app.protocol.WebcamControlUpdatePayload
import com.droidlink.app.transfer.BandwidthQosController
import com.droidlink.app.transfer.QosActivityReason
import com.droidlink.app.transfer.QosThrottleStatus
import com.droidlink.app.transfer.TokenBucketRateLimiter
import com.droidlink.app.webcam.WebcamControlClamper
import com.droidlink.app.webcam.WebcamHardwareControlAdapter
import com.droidlink.app.webcam.WebcamLensMode
import com.droidlink.app.webcam.WebcamLiveControlHandler
import com.droidlink.app.webcam.WebcamLiveControlState
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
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
import java.util.concurrent.atomic.AtomicLong

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], application = Application::class)
@ConscryptMode(ConscryptMode.Mode.OFF)
class ProAvQosDictationTest {

    private class RecordingRouter : DroidLinkTransportRouter {
        override val localDeviceId: String = "android-batch7a-test"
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

    private class FakeWebcamHardwareAdapter(
        initialState: WebcamLiveControlState
    ) : WebcamHardwareControlAdapter {
        var state: WebcamLiveControlState = initialState
        var applyCount: Int = 0

        override fun currentSnapshot(sessionId: String): WebcamLiveControlState =
            state.copy(sessionId = sessionId)

        override fun applyLiveControl(
            sessionId: String,
            lens: WebcamLensMode?,
            zoomRatio: Float?,
            torchEnabled: Boolean?,
            backgroundBlurEnabled: Boolean?
        ): WebcamLiveControlState {
            applyCount++
            val nextLens = lens ?: state.activeLens
            val nextZoom = zoomRatio ?: state.zoomRatio
            val nextTorch = WebcamControlClamper.resolveTorch(
                requested = torchEnabled ?: state.torchEnabled,
                lens = nextLens
            )
            val nextBlur = backgroundBlurEnabled ?: state.backgroundBlurEnabled
            state = state.copy(
                sessionId = sessionId,
                activeLens = nextLens,
                zoomRatio = WebcamControlClamper.clampZoom(nextZoom, state.minZoomRatio, state.maxZoomRatio),
                torchEnabled = nextTorch,
                backgroundBlurEnabled = nextBlur
            )
            return state
        }
    }

    // MARK: - [FEAT-20.1] Live Webcam Controls (Clamping, Lens Fallback, Torch, Blur, Ack)

    @Test
    fun webcamControlClamperClampsZoomResolvesLensesAndProtectsFrontTorch() {
        assertEquals(1.0f, WebcamControlClamper.clampZoom(0.15f), 0.001f)
        assertEquals(1.0f, WebcamControlClamper.clampZoom(Float.NaN), 0.001f)
        assertEquals(1.0f, WebcamControlClamper.clampZoom(Float.POSITIVE_INFINITY), 0.001f)
        assertEquals(2.75f, WebcamControlClamper.clampZoom(2.75f), 0.001f)
        assertEquals(4.0f, WebcamControlClamper.clampZoom(12.0f), 0.001f)
        assertEquals(2.5f, WebcamControlClamper.clampZoom(3.8f, deviceMin = 1.0f, deviceMax = 2.5f), 0.001f)

        // Fallback when ultrawide sensor is absent
        assertEquals(
            WebcamLensMode.WIDE,
            WebcamControlClamper.resolveLens("ultrawide", listOf(WebcamLensMode.WIDE, WebcamLensMode.FRONT))
        )
        assertEquals(
            WebcamLensMode.ULTRAWIDE,
            WebcamControlClamper.resolveLens("ultrawide", listOf(WebcamLensMode.WIDE, WebcamLensMode.ULTRAWIDE, WebcamLensMode.FRONT))
        )

        // Torch strictly disabled on front lens
        assertFalse(WebcamControlClamper.resolveTorch(requested = true, lens = WebcamLensMode.FRONT))
        assertTrue(WebcamControlClamper.resolveTorch(requested = true, lens = WebcamLensMode.WIDE))
        assertTrue(WebcamControlClamper.resolveTorch(requested = true, lens = WebcamLensMode.ULTRAWIDE))
    }

    @Test
    fun webcamLiveControlHandlerHandlesProtocolEnvelopeAndEmitsStateAck() = runBlocking {
        val router = RecordingRouter()
        val adapter = FakeWebcamHardwareAdapter(
            WebcamLiveControlState(
                sessionId = "cam-7a",
                activeLens = WebcamLensMode.WIDE,
                supportedLenses = listOf(WebcamLensMode.WIDE, WebcamLensMode.ULTRAWIDE, WebcamLensMode.FRONT),
                zoomRatio = 1.0f,
                minZoomRatio = 1.0f,
                maxZoomRatio = 4.0f,
                torchEnabled = false,
                backgroundBlurEnabled = false
            )
        )
        val handler = WebcamLiveControlHandler(router = router, adapter = adapter)

        val updateFrame = ProtocolCodec.encodeEnvelope(
            type = MessageTypes.WEBCAM_CONTROL_UPDATE,
            deviceId = "mac-host-1",
            payload = WebcamControlUpdatePayload(
                sessionId = "cam-7a",
                cameraFacing = "ultrawide",
                zoomRatio = 6.5,
                torchEnabled = true,
                portraitBlur = true
            ),
            serializer = WebcamControlUpdatePayload.serializer()
        )
        handler.handle(ProtocolCodec.decodeRaw(updateFrame))

        assertEquals(1, adapter.applyCount)
        assertEquals(WebcamLensMode.ULTRAWIDE, handler.state.value.activeLens)
        assertEquals(4.0f, handler.state.value.zoomRatio, 0.001f)
        assertTrue(handler.state.value.torchEnabled)
        assertTrue(handler.state.value.backgroundBlurEnabled)

        assertEquals(1, router.sentFrames.size)
        assertEquals(MessageTypes.WEBCAM_CONTROL_STATE, router.sentFrames[0].first)
        val ackEnv = ProtocolCodec.decodeRaw(router.sentFrames[0].second)
        val ackPayload = ProtocolCodec.decodePayload(ackEnv, WebcamControlStatePayload.serializer())
        assertEquals("ultrawide", ackPayload.cameraFacing)
        assertEquals(4.0, ackPayload.zoomRatio, 0.001)
        assertEquals(0.5, ackPayload.minZoomRatio, 0.001) // Signals ultrawide support wire-compatibly
        assertTrue(ackPayload.torchEnabled)
        assertTrue(ackPayload.portraitBlur)

        // Switching to front must automatically force torch off even when torchEnabled is omitted
        val frontFrame = ProtocolCodec.encodeEnvelope(
            type = MessageTypes.WEBCAM_CONTROL_UPDATE,
            deviceId = "mac-host-1",
            payload = WebcamControlUpdatePayload(
                sessionId = "cam-7a",
                cameraFacing = "front"
            ),
            serializer = WebcamControlUpdatePayload.serializer()
        )
        handler.handle(ProtocolCodec.decodeRaw(frontFrame))
        assertEquals(WebcamLensMode.FRONT, handler.state.value.activeLens)
        assertFalse(handler.state.value.torchEnabled)
    }

    // MARK: - [FEAT-20.2] Smart Bandwidth Throttling (QoS)

    @Test
    fun tokenBucketRateLimiterEnforcesDeterministicDelayAndRestoresUnlimited() {
        val fakeClockNanos = AtomicLong(1_000_000_000L)
        val limiter = TokenBucketRateLimiter(
            burstWindowSeconds = 0.25,
            clockNanos = { fakeClockNanos.get() }
        )

        // Unlimited initially -> zero wait
        assertNull(limiter.currentRateBytesPerSecond())
        assertEquals(0L, limiter.reserveDelayMs(4_000_000))

        // Cap to 16 Mbps = 2_000_000 B/s; burst capacity = 500_000 B
        limiter.setRateLimitBytesPerSecond(2_000_000.0)
        assertEquals(0L, limiter.reserveDelayMs(500_000))

        // Immediate extra 1_000_000 B -> 500 ms wait
        val waitMs = limiter.reserveDelayMs(1_000_000)
        assertEquals(500L, waitMs)

        // Advance clock by 750 ms -> refilled to capacity
        fakeClockNanos.addAndGet(750_000_000L)
        assertEquals(0L, limiter.reserveDelayMs(500_000))

        // Clear rate limit -> full speed restored immediately
        limiter.setRateLimitBytesPerSecond(null)
        assertNull(limiter.currentRateBytesPerSecond())
        assertEquals(0L, limiter.reserveDelayMs(8_000_000))
    }

    @Test
    fun bandwidthQosControllerCapsOnCallsAndStreamsAndRestoresFullSpeed() {
        val fakeClockNanos = AtomicLong(10_000_000_000L)
        val qos = BandwidthQosController(clockNanos = { fakeClockNanos.get() })

        assertEquals(QosThrottleStatus.UNLIMITED, qos.status.value)

        // Active webcam stream -> 24 Mbps
        qos.setWebcamStreamActive(true)
        assertTrue(qos.status.value.isThrottled)
        assertEquals(24.0, qos.status.value.effectiveCapMbps ?: 0.0, 0.001)
        assertTrue(qos.status.value.badgeText.contains("24 Mbps"))

        // Active phone call -> stricter 16 Mbps wins
        qos.setPhoneCallActive(true)
        assertEquals(16.0, qos.status.value.effectiveCapMbps ?: 0.0, 0.001)
        assertTrue(QosActivityReason.PHONE_CALL in qos.status.value.activeReasons)
        assertTrue(QosActivityReason.VIRTUAL_WEBCAM in qos.status.value.activeReasons)

        // Phone call ends -> relaxes back to 24 Mbps webcam cap
        qos.setPhoneCallActive(false)
        assertEquals(24.0, qos.status.value.effectiveCapMbps ?: 0.0, 0.001)

        // Webcam stream ends -> full unlimited speed restored
        qos.setWebcamStreamActive(false)
        assertEquals(QosThrottleStatus.UNLIMITED, qos.status.value)
        assertNull(qos.rateLimiter.currentRateBytesPerSecond())

        // Conference call + mirror cleared cleanly on disconnect
        qos.setConferenceCallActive(true, appName = "Meet")
        qos.setScreenMirrorActive(true)
        assertEquals("Meet Call Active", qos.status.value.primaryReasonLabel)
        qos.clearAllAutomaticSignals()
        assertEquals(QosThrottleStatus.UNLIMITED, qos.status.value)
    }

    // MARK: - [FEAT-20.3] Voice-to-Mac Dictation Sanitization, Diffing & Offline Gate

    @Test
    fun dictationTextSanitizerStripsControlCharsAndDiffsInterimCorrectionsCleanly() {
        val cleaned = DictationTextSanitizer.sanitize("Hi\u0000\u0007 Mac\r\nLine\t2\u007F")
        assertEquals("Hi Mac\nLine\t2", cleaned)

        assertEquals(
            DictationChunkDiff(backspaceCount = 0, textToInsert = " world"),
            DictationTextSanitizer.diff("hello", "hello world")
        )
        assertEquals(
            DictationChunkDiff(backspaceCount = 1, textToInsert = "ur"),
            DictationTextSanitizer.diff("meet at for", "meet at four")
        )
        assertTrue(DictationTextSanitizer.diff("same", "same").isNoOp)
    }

    @Test
    fun voiceDictationSenderEnforcesOfflineOnlyAndPermissionAndStreamsMonotonicChunks() {
        val app = ApplicationProvider.getApplicationContext<Application>()
        val router = RecordingRouter()
        val syncScope = CoroutineScope(SupervisorJob() + Dispatchers.Unconfined)

        // 1. Missing RECORD_AUDIO permission -> refuses to start
        val noPermSender = VoiceDictationSender(
            context = app,
            router = router,
            scope = syncScope,
            onDeviceSupportChecker = { true },
            recordAudioPermissionChecker = { false }
        )
        assertFalse(noPermSender.startDictation(bindPlatformRecognizer = false))
        assertEquals(DictationSenderStatus.PERMISSION_REQUIRED, noPermSender.state.value.status)

        // 2. Missing on-device offline speech support -> refuses cloud upload
        val noOfflineSender = VoiceDictationSender(
            context = app,
            router = router,
            scope = syncScope,
            onDeviceSupportChecker = { false },
            recordAudioPermissionChecker = { true }
        )
        assertFalse(noOfflineSender.startDictation(bindPlatformRecognizer = false))
        assertEquals(DictationSenderStatus.UNAVAILABLE_OFFLINE, noOfflineSender.state.value.status)

        // 3. Offline-capable + granted -> emits start, deduplicated monotonic chunks, and stop
        val sender = VoiceDictationSender(
            context = app,
            router = router,
            scope = syncScope,
            onDeviceSupportChecker = { true },
            recordAudioPermissionChecker = { true }
        )
        assertTrue(sender.startDictation(locale = "en-US", targetDeviceId = "mac-1", bindPlatformRecognizer = false))
        assertTrue(sender.state.value.isListening)

        val c1 = sender.emitRecognizedText("hello\u0007", isFinal = false)
        assertNotNull(c1)
        assertEquals(1, c1?.seq)
        assertEquals("hello", c1?.text)

        // Identical interim partial is deduplicated
        assertNull(sender.emitRecognizedText("hello", isFinal = false))

        // Final utterance gets seq 2 and clears interim
        val c2 = sender.emitRecognizedText("hello world", isFinal = true, confidence = 0.96)
        assertNotNull(c2)
        assertEquals(2, c2?.seq)
        assertTrue(c2?.isFinal == true)
        assertEquals("", sender.state.value.interimTranscript)
        assertEquals("hello world", sender.state.value.lastFinalTranscript)

        sender.stopDictation(reason = "user_stopped")
        assertFalse(sender.state.value.isListening)
        assertEquals(DictationSenderStatus.IDLE, sender.state.value.status)

        val sentTypes = router.sentFrames.map { it.first }
        assertEquals(
            listOf(
                MessageTypes.VOICE_DICTATION_START,
                MessageTypes.VOICE_DICTATION_CHUNK,
                MessageTypes.VOICE_DICTATION_CHUNK,
                MessageTypes.VOICE_DICTATION_STOP
            ),
            sentTypes
        )
    }
}
