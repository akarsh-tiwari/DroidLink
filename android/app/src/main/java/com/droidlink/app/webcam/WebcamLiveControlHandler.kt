// Built with DroidLink by Vaibhav Tripathi.
package com.droidlink.app.webcam

import androidx.annotation.Keep
import com.droidlink.app.protocol.DroidLinkFeatureModule
import com.droidlink.app.protocol.DroidLinkTransportRouter
import com.droidlink.app.protocol.MessageTypes
import com.droidlink.app.protocol.ProtocolCodec
import com.droidlink.app.protocol.RawWireEnvelope
import com.droidlink.app.protocol.WebcamControlStatePayload
import com.droidlink.app.protocol.WebcamControlUpdatePayload
import com.droidlink.app.system.CameraXWebcamStreamer
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlin.math.roundToInt

@Keep
enum class WebcamLensMode(
    val wireValue: String,
    val displayLabel: String
) {
    WIDE("wide", "Wide"),
    ULTRAWIDE("ultrawide", "Ultrawide"),
    FRONT("front", "Front");

    companion object {
        fun fromWire(raw: String?): WebcamLensMode = when (raw?.trim()?.lowercase()) {
            "ultrawide", "ultra_wide", "ultra-wide", "back_ultrawide" -> ULTRAWIDE
            "front", "selfie" -> FRONT
            else -> WIDE
        }
    }
}

@Keep
data class WebcamLiveControlState(
    val sessionId: String = "webcam-live",
    val activeLens: WebcamLensMode = WebcamLensMode.WIDE,
    val supportedLenses: List<WebcamLensMode> = listOf(WebcamLensMode.WIDE, WebcamLensMode.FRONT),
    val zoomRatio: Float = 1.0f,
    val minZoomRatio: Float = 1.0f,
    val maxZoomRatio: Float = 4.0f,
    val torchEnabled: Boolean = false,
    val backgroundBlurEnabled: Boolean = false
)

/**
 * Pure deterministic clamping & lens-normalization rules shared across Android live webcam controls
 * and JVM unit tests (`[FEAT-20]`).
 */
object WebcamControlClamper {
    const val MIN_ZOOM: Float = 1.0f
    const val MAX_ZOOM: Float = 4.0f

    fun clampZoom(
        requested: Float,
        deviceMin: Float = MIN_ZOOM,
        deviceMax: Float = MAX_ZOOM
    ): Float {
        val safeMin = if (deviceMin.isFinite()) maxOf(MIN_ZOOM, deviceMin) else MIN_ZOOM
        val safeMaxCandidate = if (deviceMax.isFinite()) deviceMax else MAX_ZOOM
        val safeMax = maxOf(safeMin, minOf(MAX_ZOOM, safeMaxCandidate))
        if (!requested.isFinite()) return safeMin
        val clamped = requested.coerceIn(safeMin, safeMax)
        return (clamped * 100f).roundToInt() / 100f
    }

    fun resolveLens(
        requestedWire: String?,
        supported: List<WebcamLensMode> = WebcamLensMode.entries
    ): WebcamLensMode {
        val available = if (supported.isEmpty()) listOf(WebcamLensMode.WIDE, WebcamLensMode.FRONT) else supported
        val target = WebcamLensMode.fromWire(requestedWire)
        if (target in available) return target
        if (target == WebcamLensMode.ULTRAWIDE && WebcamLensMode.WIDE in available) {
            return WebcamLensMode.WIDE
        }
        return available.first()
    }

    fun resolveTorch(requested: Boolean, lens: WebcamLensMode): Boolean =
        if (lens == WebcamLensMode.FRONT) false else requested
}

/**
 * Hardware control seam allowing `WebcamLiveControlHandler` to be tested deterministically
 * without physical CameraX hardware while delegating directly to `CameraXWebcamStreamer` at runtime.
 */
interface WebcamHardwareControlAdapter {
    fun currentSnapshot(sessionId: String): WebcamLiveControlState
    fun applyLiveControl(
        sessionId: String,
        lens: WebcamLensMode?,
        zoomRatio: Float?,
        torchEnabled: Boolean?,
        backgroundBlurEnabled: Boolean?
    ): WebcamLiveControlState
}

class CameraXWebcamHardwareAdapter(
    private val streamerProvider: () -> CameraXWebcamStreamer,
    private val onStateSynced: ((WebcamLiveControlState) -> Unit)? = null
) : WebcamHardwareControlAdapter {

    override fun currentSnapshot(sessionId: String): WebcamLiveControlState {
        val snap = streamerProvider().getLiveControlSnapshot()
        return snap.toDomainState(sessionId)
    }

    override fun applyLiveControl(
        sessionId: String,
        lens: WebcamLensMode?,
        zoomRatio: Float?,
        torchEnabled: Boolean?,
        backgroundBlurEnabled: Boolean?
    ): WebcamLiveControlState {
        val snap = streamerProvider().applyLiveWebcamControl(
            lensWire = lens?.wireValue,
            zoomRatio = zoomRatio,
            torchEnabled = torchEnabled,
            backgroundBlurEnabled = backgroundBlurEnabled
        )
        val state = snap.toDomainState(sessionId)
        onStateSynced?.invoke(state)
        return state
    }

    private fun CameraXWebcamStreamer.LiveControlSnapshot.toDomainState(sessionId: String): WebcamLiveControlState {
        val lenses = supportedLensWires.map { WebcamLensMode.fromWire(it) }.distinct()
            .ifEmpty { listOf(WebcamLensMode.WIDE, WebcamLensMode.FRONT) }
        val active = WebcamControlClamper.resolveLens(activeLensWire, lenses)
        val clampedZoom = WebcamControlClamper.clampZoom(zoomRatio, minZoomRatio, maxZoomRatio)
        return WebcamLiveControlState(
            sessionId = sessionId,
            activeLens = active,
            supportedLenses = lenses,
            zoomRatio = clampedZoom,
            minZoomRatio = maxOf(WebcamControlClamper.MIN_ZOOM, minZoomRatio),
            maxZoomRatio = maxOf(
                maxOf(WebcamControlClamper.MIN_ZOOM, minZoomRatio),
                minOf(WebcamControlClamper.MAX_ZOOM, maxZoomRatio)
            ),
            torchEnabled = WebcamControlClamper.resolveTorch(torchEnabled, active),
            backgroundBlurEnabled = backgroundBlurEnabled
        )
    }
}

/**
 * `[FEAT-20]` Android Live Webcam Control Handler.
 *
 * Receives authenticated Protocol V2 `webcam_control_update` envelopes from Mac, applies CameraX
 * lens selection (`Wide` / `Ultrawide` / `Front`), clamped digital zoom (`1.0x–4.0x`), rear-only
 * torch toggle, and lightweight on-device background blur without dropping the active stream where
 * hardware allows, then emits `webcam_control_state` acknowledgments back to Mac.
 */
class WebcamLiveControlHandler(
    private val router: DroidLinkTransportRouter,
    private val adapter: WebcamHardwareControlAdapter
) : DroidLinkFeatureModule {

    override val handledTypes: Set<String> = setOf(
        MessageTypes.WEBCAM_CONTROL_UPDATE
    )

    private val _state = MutableStateFlow(adapter.currentSnapshot("webcam-live"))
    val state: StateFlow<WebcamLiveControlState> = _state.asStateFlow()

    fun applyUpdate(update: WebcamControlUpdatePayload): WebcamControlStatePayload {
        val sessionId = update.sessionId.ifBlank { _state.value.sessionId }
        val current = adapter.currentSnapshot(sessionId)
        val resolvedLens = update.cameraFacing?.let {
            WebcamControlClamper.resolveLens(it, current.supportedLenses)
        }
        val effectiveLens = resolvedLens ?: current.activeLens
        val clampedZoom = update.zoomRatio?.let {
            WebcamControlClamper.clampZoom(it.toFloat(), current.minZoomRatio, current.maxZoomRatio)
        }
        val resolvedTorch = update.torchEnabled?.let {
            WebcamControlClamper.resolveTorch(it, effectiveLens)
        } ?: if (effectiveLens == WebcamLensMode.FRONT && current.torchEnabled) false else null

        val applied = adapter.applyLiveControl(
            sessionId = sessionId,
            lens = resolvedLens,
            zoomRatio = clampedZoom,
            torchEnabled = resolvedTorch,
            backgroundBlurEnabled = update.portraitBlur
        )
        _state.value = applied

        // Encode ultrawide hardware support wire-compatibly via minZoomRatio (< 0.85 signals ultrawide).
        val wireMinZoom = if (WebcamLensMode.ULTRAWIDE in applied.supportedLenses) 0.5 else applied.minZoomRatio.toDouble()

        return WebcamControlStatePayload(
            sessionId = applied.sessionId,
            cameraFacing = applied.activeLens.wireValue,
            zoomRatio = applied.zoomRatio.toDouble(),
            minZoomRatio = wireMinZoom,
            maxZoomRatio = applied.maxZoomRatio.toDouble(),
            torchEnabled = applied.torchEnabled,
            portraitBlur = applied.backgroundBlurEnabled
        )
    }

    override suspend fun handle(envelope: RawWireEnvelope) {
        if (envelope.type != MessageTypes.WEBCAM_CONTROL_UPDATE) return
        val update = ProtocolCodec.decodePayload(envelope, WebcamControlUpdatePayload.serializer())
        val ack = applyUpdate(update)
        runCatching {
            router.send(
                type = MessageTypes.WEBCAM_CONTROL_STATE,
                payload = ack,
                serializer = WebcamControlStatePayload.serializer(),
                targetDeviceId = envelope.deviceId
            )
        }
    }
}
