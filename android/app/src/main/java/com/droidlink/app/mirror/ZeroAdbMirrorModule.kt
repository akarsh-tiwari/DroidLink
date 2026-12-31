package com.droidlink.app.mirror

import android.content.Context
import android.content.Intent
import com.droidlink.app.protocol.DroidLinkFeatureModule
import com.droidlink.app.protocol.DroidLinkPorts
import com.droidlink.app.protocol.DroidLinkTransportRouter
import com.droidlink.app.protocol.MessageTypes
import com.droidlink.app.protocol.MirrorConfigPayload
import com.droidlink.app.protocol.MirrorInputPayload
import com.droidlink.app.protocol.MirrorStartPayload
import com.droidlink.app.protocol.MirrorStatusPayload
import com.droidlink.app.protocol.MirrorStopPayload
import com.droidlink.app.protocol.ProtocolCodec
import com.droidlink.app.protocol.RawWireEnvelope
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.launch

data class PendingMirrorStartRequest(
    val requestedByDeviceId: String,
    val config: MirrorStartPayload
)

/**
 * Coordinates Zero-ADB Screen Mirroring control signaling between macOS and Android:
 * - Routes `mirror_input` to `DroidLinkAccessibilityService` (tap, drag, scroll, text, Back/Home/Recents)
 * - Surfaces Mac-initiated `mirror_start` requests to the UI for one-tap MediaProjection approval
 * - Publishes live `mirror_status` updates back to Mac over the mTLS control plane.
 */
class ZeroAdbMirrorModule(
    context: Context,
    private val router: DroidLinkTransportRouter,
    private val macHostsProvider: () -> List<String>
) : DroidLinkFeatureModule {

    private val appContext = context.applicationContext
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    override val handledTypes: Set<String> = setOf(
        MessageTypes.MIRROR_START,
        MessageTypes.MIRROR_STOP,
        MessageTypes.MIRROR_CONFIG,
        MessageTypes.MIRROR_INPUT
    )

    val streamState: StateFlow<MirrorStreamUiState> = ScreenMirrorService.state
    val accessibilityReady: StateFlow<Boolean> = DroidLinkAccessibilityService.isConnected

    private val _pendingStartRequest = MutableStateFlow<PendingMirrorStartRequest?>(null)
    val pendingStartRequest: StateFlow<PendingMirrorStartRequest?> = _pendingStartRequest.asStateFlow()

    private val _accessibilityWarning = MutableStateFlow(false)
    val accessibilityWarning: StateFlow<Boolean> = _accessibilityWarning.asStateFlow()

    @Volatile
    private var lastAccessibilityAlertMs: Long = 0L

    init {
        scope.launch {
            ScreenMirrorService.state.collectLatest { st ->
                publishStatus(st)
            }
        }
        scope.launch {
            DroidLinkAccessibilityService.isConnected.collectLatest { ready ->
                if (ready && _accessibilityWarning.value) {
                    _accessibilityWarning.value = false
                    lastAccessibilityAlertMs = 0L
                    publishStatus(streamState.value, messageOverride = streamState.value.lastError)
                }
            }
        }
    }

    fun startWithProjectionConsent(
        resultCode: Int,
        resultData: Intent,
        config: MirrorStartPayload = _pendingStartRequest.value?.config ?: MirrorStartPayload()
    ) {
        _pendingStartRequest.value = null
        val advertisedHost = config.targetHost?.trim()?.takeIf { it.isNotEmpty() }
        val hosts = buildList {
            if (advertisedHost != null) add(advertisedHost)
            addAll(macHostsProvider().map { it.trim() }.filter { it.isNotEmpty() })
        }.distinct()
        if (hosts.isEmpty()) {
            scope.launch {
                publishStatus(
                    MirrorStreamUiState(
                        isActive = false,
                        lastError = "No paired Mac Wi-Fi IP available for screen mirroring"
                    )
                )
            }
            return
        }
        val port = config.streamPort.takeIf { it in 1024..65535 } ?: DroidLinkPorts.MIRROR_STREAM_PORT
        ScreenMirrorService.startMirroring(
            context = appContext,
            resultCode = resultCode,
            resultData = resultData,
            targetHosts = hosts,
            port = port,
            maxWidth = config.maxWidth,
            maxHeight = config.maxHeight,
            fps = config.fps,
            bitrateBps = config.bitrateBps,
            includeAudio = config.includeAudio
        )
    }

    fun updateLiveMirrorConfig(
        fps: Int? = null,
        bitrateBps: Int? = null,
        includeAudio: Boolean? = null,
        requestKeyFrame: Boolean = false
    ) {
        ScreenMirrorService.updateConfig(
            fps = fps,
            bitrateBps = bitrateBps,
            includeAudio = includeAudio,
            requestKeyFrame = requestKeyFrame
        )
    }

    fun dismissPendingRequest() {
        _pendingStartRequest.value = null
    }

    /**
     * Coordinates a Single-App Mirror launch request (`[FEAT-9]`) with the Zero-ADB Mirror session.
     * If a mirror stream is already active, updates its target FPS/bitrate in place; otherwise
     * surfaces a pending MediaProjection request for one-tap user consent.
     */
    fun requestMirrorFromSingleApp(
        config: MirrorStartPayload,
        requestedByDeviceId: String
    ) {
        if (streamState.value.isActive) {
            ScreenMirrorService.updateConfig(
                fps = config.fps,
                bitrateBps = config.bitrateBps,
                includeAudio = config.includeAudio,
                requestKeyFrame = true
            )
            return
        }
        _pendingStartRequest.value = PendingMirrorStartRequest(
            requestedByDeviceId = requestedByDeviceId,
            config = config
        )
        scope.launch {
            publishStatus(
                st = streamState.value,
                messageOverride = "Tap 'Approve Mirroring' on your Android screen for Single-App Mirror"
            )
        }
    }

    fun stopMirroring() {
        _pendingStartRequest.value = null
        ScreenMirrorService.stopMirroring(appContext)
        scope.launch {
            runCatching {
                router.send(
                    type = MessageTypes.MIRROR_STOP,
                    payload = MirrorStopPayload(reason = "Stopped on Android"),
                    serializer = MirrorStopPayload.serializer()
                )
            }
        }
    }

    override suspend fun handle(envelope: RawWireEnvelope) {
        when (envelope.type) {
            MessageTypes.MIRROR_START -> {
                val payload = runCatching {
                    ProtocolCodec.decodePayload(envelope, MirrorStartPayload.serializer())
                }.getOrDefault(MirrorStartPayload(streamPort = DroidLinkPorts.MIRROR_STREAM_PORT))
                if (streamState.value.isActive) {
                    ScreenMirrorService.updateConfig(
                        fps = payload.fps,
                        bitrateBps = payload.bitrateBps,
                        includeAudio = payload.includeAudio,
                        requestKeyFrame = true
                    )
                    publishStatus(st = streamState.value, messageOverride = null)
                    return
                }
                _pendingStartRequest.value = PendingMirrorStartRequest(
                    requestedByDeviceId = envelope.deviceId,
                    config = payload
                )
                publishStatus(
                    st = streamState.value,
                    messageOverride = "Tap 'Approve Mirroring' on your Android screen to begin"
                )
            }

            MessageTypes.MIRROR_STOP -> {
                _pendingStartRequest.value = null
                ScreenMirrorService.stopMirroring(appContext)
            }

            MessageTypes.MIRROR_CONFIG -> {
                val cfg = runCatching {
                    ProtocolCodec.decodePayload(envelope, MirrorConfigPayload.serializer())
                }.getOrNull() ?: return
                ScreenMirrorService.updateConfig(
                    fps = cfg.fps,
                    bitrateBps = cfg.bitrateBps,
                    includeAudio = cfg.includeAudio,
                    requestKeyFrame = cfg.requestKeyFrame
                )
            }

            MessageTypes.MIRROR_INPUT -> {
                val input = runCatching {
                    ProtocolCodec.decodePayload(envelope, MirrorInputPayload.serializer())
                }.getOrNull() ?: return
                val handled = DroidLinkAccessibilityService.handleMirrorInput(input)
                if (!handled) {
                    _accessibilityWarning.value = true
                    val now = System.currentTimeMillis()
                    if (now - lastAccessibilityAlertMs >= ACCESSIBILITY_ALERT_THROTTLE_MS) {
                        lastAccessibilityAlertMs = now
                        publishStatus(
                            st = streamState.value,
                            messageOverride = "Enable DroidLink Accessibility Service on Android for remote touch & keys"
                        )
                    }
                } else if (_accessibilityWarning.value) {
                    _accessibilityWarning.value = false
                }
            }
        }
    }

    private suspend fun publishStatus(
        st: MirrorStreamUiState,
        messageOverride: String? = st.lastError
    ) {
        val accessibilityReadyNow = DroidLinkAccessibilityService.isConnected.value
        val effectiveMessage = messageOverride ?: if (!accessibilityReadyNow && _accessibilityWarning.value) {
            "Enable DroidLink Accessibility Service on Android for remote touch & keys"
        } else {
            st.lastError
        }
        runCatching {
            router.send(
                type = MessageTypes.MIRROR_STATUS,
                payload = MirrorStatusPayload(
                    active = st.isActive,
                    width = st.width,
                    height = st.height,
                    rotationDegrees = st.rotationDegrees,
                    fps = st.fps,
                    accessibilityReady = accessibilityReadyNow,
                    encryptedTls = st.encryptedTls,
                    message = effectiveMessage,
                    audioActive = st.audioActive,
                    targetFps = st.targetFps,
                    bitrateBps = st.bitrateBps
                ),
                serializer = MirrorStatusPayload.serializer()
            )
        }
    }

    companion object {
        private const val ACCESSIBILITY_ALERT_THROTTLE_MS = 4_000L
    }
}
