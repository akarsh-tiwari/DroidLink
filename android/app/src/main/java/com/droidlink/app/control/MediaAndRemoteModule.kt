package com.droidlink.app.control

import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.database.ContentObserver
import android.graphics.Bitmap
import android.media.AudioManager
import android.media.MediaMetadata
import android.media.session.MediaController
import android.media.session.MediaSessionManager
import android.media.session.PlaybackState
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.provider.Settings
import android.util.Base64
import android.view.KeyEvent
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Button
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.unit.dp
import android.util.Log
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import com.droidlink.app.protocol.DroidLinkFeatureModule
import com.droidlink.app.protocol.DroidLinkTransportRouter
import com.droidlink.app.protocol.MediaCommandPayload
import com.droidlink.app.protocol.MediaStatePayload
import com.droidlink.app.protocol.MessageTypes
import com.droidlink.app.protocol.PresentationCommandPayload
import com.droidlink.app.protocol.PresentationStatePayload
import com.droidlink.app.protocol.ProtocolCodec
import com.droidlink.app.protocol.RawWireEnvelope
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import java.io.ByteArrayOutputStream

/**
 * Android side of Media Control & Presentation Remote (`[OPT-3]`):
 * - 100% event-driven (zero periodic polling loop): uses [MediaSessionManager.OnActiveSessionsChangedListener],
 *   per-session [MediaController.Callback], and system volume observer strictly while at least one
 *   Mac session is connected.
 * - Executes play/pause/next/prev/seek/volume commands from Mac
 * - Sends Presentation Remote slide & laser pointer commands to Mac
 */
class MediaAndRemoteModule(
    context: Context,
    private val router: DroidLinkTransportRouter
) : DroidLinkFeatureModule {

    private val appContext = context.applicationContext
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val mainHandler = Handler(Looper.getMainLooper())
    private val audioManager = appContext.getSystemService(Context.AUDIO_SERVICE) as AudioManager
    private val mediaSessionManager = appContext.getSystemService(Context.MEDIA_SESSION_SERVICE) as MediaSessionManager
    internal val listenerComponent: ComponentName = ComponentName(
        appContext,
        "com.macconnect.app.sync.MacConnectNotificationListener"
    )

    override val handledTypes: Set<String> = setOf(
        MessageTypes.MEDIA_COMMAND,
        MessageTypes.PRESENTATION_STATE
    )

    private val _presentationState = MutableStateFlow(
        PresentationStatePayload(active = false, appName = "Mac")
    )
    val presentationState: StateFlow<PresentationStatePayload> = _presentationState.asStateFlow()

    private val _isNotificationAccessGranted = MutableStateFlow(checkNotificationAccessGranted())
    val isNotificationAccessGranted: StateFlow<Boolean> = _isNotificationAccessGranted.asStateFlow()

    @Volatile
    var isObserving: Boolean = false
        private set

    @Volatile
    private var hasActiveMacSession: Boolean = false

    private val controllerLock = Any()
    private val attachedControllers = LinkedHashMap<MediaController, MediaController.Callback>()
    private var activeSessionsListener: MediaSessionManager.OnActiveSessionsChangedListener? = null
    private var volumeContentObserver: ContentObserver? = null
    private var volumeBroadcastReceiver: BroadcastReceiver? = null
    private var lastPushedSignature: String? = null

    /**
     * `[OPT-3]` Gates media & volume observer registration strictly to active Mac connectivity.
     * Zero listeners or callbacks remain registered while disconnected.
     */
    fun onConnectionStateChanged(connected: Boolean) {
        hasActiveMacSession = connected
        if (connected) {
            startMediaObserver()
        } else {
            stopMediaObserver()
        }
    }

    fun refreshNotificationAccessStatus(): Boolean {
        val granted = checkNotificationAccessGranted()
        _isNotificationAccessGranted.value = granted
        return granted
    }

    private fun checkNotificationAccessGranted(): Boolean {
        return runCatching {
            NotificationManagerCompat.getEnabledListenerPackages(appContext).contains(appContext.packageName)
        }.getOrDefault(false)
    }

    fun startMediaObserver() {
        val accessGranted = refreshNotificationAccessStatus()
        if (!accessGranted) {
            Log.w(
                TAG,
                "Notification Listener access is not granted; enable DroidLink in Notification Access settings for Mac media control & Now Playing."
            )
        }
        if (isObserving) return
        isObserving = true

        // 1. Register active media sessions listener (requires Notification Listener access; fail-safe if absent)
        val sessionsListener = MediaSessionManager.OnActiveSessionsChangedListener { controllers ->
            rebindControllerCallbacks(controllers.orEmpty())
            scheduleStatePush()
        }
        activeSessionsListener = sessionsListener
        runCatching {
            mediaSessionManager.addOnActiveSessionsChangedListener(
                sessionsListener,
                listenerComponent,
                mainHandler
            )
        }.onFailure { err ->
            if (err is SecurityException) {
                _isNotificationAccessGranted.value = false
                Log.w(TAG, "MediaSessionManager listener registration denied (Notification Access missing)", err)
            } else {
                Log.w(TAG, "MediaSessionManager listener registration failed: ${err.message}")
            }
        }
        val initialControllers = runCatching {
            mediaSessionManager.getActiveSessions(listenerComponent)
        }.onFailure { err ->
            if (err is SecurityException) {
                _isNotificationAccessGranted.value = false
                Log.w(TAG, "MediaSessionManager.getActiveSessions denied (Notification Access missing)", err)
            }
        }.getOrDefault(emptyList())
        rebindControllerCallbacks(initialControllers)

        // 2. Register system volume observer + VOLUME_CHANGED broadcast receiver
        val observer = object : ContentObserver(mainHandler) {
            override fun onChange(selfChange: Boolean) {
                scheduleStatePush()
            }
        }
        volumeContentObserver = observer
        runCatching {
            appContext.contentResolver.registerContentObserver(
                Settings.System.CONTENT_URI,
                true,
                observer
            )
        }

        val volReceiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context?, intent: Intent?) {
                if (intent?.action == VOLUME_CHANGED_ACTION) {
                    scheduleStatePush()
                }
            }
        }
        volumeBroadcastReceiver = volReceiver
        runCatching {
            ContextCompat.registerReceiver(
                appContext,
                volReceiver,
                IntentFilter(VOLUME_CHANGED_ACTION),
                ContextCompat.RECEIVER_EXPORTED
            )
        }

        // Push initial snapshot once upon attaching
        scheduleStatePush(force = true)
    }

    fun stopMediaObserver() {
        if (!isObserving) return
        isObserving = false

        activeSessionsListener?.let { listener ->
            runCatching { mediaSessionManager.removeOnActiveSessionsChangedListener(listener) }
        }
        activeSessionsListener = null

        detachAllControllerCallbacks()

        volumeContentObserver?.let { obs ->
            runCatching { appContext.contentResolver.unregisterContentObserver(obs) }
        }
        volumeContentObserver = null

        volumeBroadcastReceiver?.let { receiver ->
            runCatching { appContext.unregisterReceiver(receiver) }
        }
        volumeBroadcastReceiver = null
        lastPushedSignature = null
    }

    override suspend fun handle(envelope: RawWireEnvelope) {
        when (envelope.type) {
            MessageTypes.MEDIA_COMMAND -> {
                val cmd = ProtocolCodec.decodePayload(envelope, MediaCommandPayload.serializer())
                executeMediaCommand(cmd)
                pushMediaStateIfChanged(force = true)
            }

            MessageTypes.PRESENTATION_STATE -> {
                val state = ProtocolCodec.decodePayload(envelope, PresentationStatePayload.serializer())
                _presentationState.value = state
            }
        }
    }

    // MARK: - Android -> Mac Presentation Remote

    fun sendPresentationAction(action: String, normX: Double? = null, normY: Double? = null) {
        scope.launch {
            router.send(
                type = MessageTypes.PRESENTATION_COMMAND,
                payload = PresentationCommandPayload(action = action, normX = normX, normY = normY),
                serializer = PresentationCommandPayload.serializer()
            )
        }
    }

    // MARK: - Event-Driven Media Session Inspection & Control

    private fun rebindControllerCallbacks(controllers: List<MediaController>) {
        synchronized(controllerLock) {
            detachAllControllerCallbacksLocked()
            if (!isObserving) return
            for (controller in controllers) {
                val cb = object : MediaController.Callback() {
                    override fun onPlaybackStateChanged(state: PlaybackState?) {
                        scheduleStatePush()
                    }

                    override fun onMetadataChanged(metadata: MediaMetadata?) {
                        scheduleStatePush()
                    }

                    override fun onAudioInfoChanged(info: MediaController.PlaybackInfo) {
                        scheduleStatePush()
                    }

                    override fun onSessionDestroyed() {
                        synchronized(controllerLock) {
                            attachedControllers.remove(controller)
                        }
                        scheduleStatePush()
                    }
                }
                runCatching {
                    controller.registerCallback(cb, mainHandler)
                    attachedControllers[controller] = cb
                }
            }
        }
    }

    private fun detachAllControllerCallbacks() {
        synchronized(controllerLock) {
            detachAllControllerCallbacksLocked()
        }
    }

    private fun detachAllControllerCallbacksLocked() {
        for ((controller, cb) in attachedControllers) {
            runCatching { controller.unregisterCallback(cb) }
        }
        attachedControllers.clear()
    }

    private fun scheduleStatePush(force: Boolean = false) {
        if (!isObserving) return
        scope.launch {
            pushMediaStateIfChanged(force = force)
        }
    }

    private fun getActiveController(): MediaController? {
        val controllers = runCatching {
            mediaSessionManager.getActiveSessions(listenerComponent)
        }.getOrDefault(emptyList())

        return controllers.firstOrNull {
            it.playbackState?.state == PlaybackState.STATE_PLAYING
        } ?: controllers.firstOrNull()
    }

    private fun executeMediaCommand(cmd: MediaCommandPayload) {
        val controller = getActiveController()
        when (cmd.command) {
            "play" -> controller?.transportControls?.play() ?: dispatchMediaKey(KeyEvent.KEYCODE_MEDIA_PLAY)
            "pause" -> controller?.transportControls?.pause() ?: dispatchMediaKey(KeyEvent.KEYCODE_MEDIA_PAUSE)
            "play_pause" -> {
                if (controller != null) {
                    val isPlaying = controller.playbackState?.state == PlaybackState.STATE_PLAYING
                    if (isPlaying) controller.transportControls.pause() else controller.transportControls.play()
                } else {
                    dispatchMediaKey(KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE)
                }
            }
            "next" -> controller?.transportControls?.skipToNext() ?: dispatchMediaKey(KeyEvent.KEYCODE_MEDIA_NEXT)
            "previous" -> controller?.transportControls?.skipToPrevious() ?: dispatchMediaKey(KeyEvent.KEYCODE_MEDIA_PREVIOUS)
            "stop" -> controller?.transportControls?.stop() ?: dispatchMediaKey(KeyEvent.KEYCODE_MEDIA_STOP)
            "seek" -> {
                val pos = cmd.value ?: return
                controller?.transportControls?.seekTo(pos)
            }
            "volume_up" -> {
                audioManager.adjustStreamVolume(AudioManager.STREAM_MUSIC, AudioManager.ADJUST_RAISE, 0)
            }
            "volume_down" -> {
                audioManager.adjustStreamVolume(AudioManager.STREAM_MUSIC, AudioManager.ADJUST_LOWER, 0)
            }
            "volume_set" -> {
                val pct = (cmd.value ?: 50L).coerceIn(0L, 100L)
                val maxVol = audioManager.getStreamMaxVolume(AudioManager.STREAM_MUSIC)
                val targetVol = ((pct / 100.0) * maxVol).toInt().coerceIn(0, maxVol)
                audioManager.setStreamVolume(AudioManager.STREAM_MUSIC, targetVol, 0)
            }
        }
    }

    private fun dispatchMediaKey(keyCode: Int) {
        val now = SystemClock.uptimeMillis()
        audioManager.dispatchMediaKeyEvent(KeyEvent(now, now, KeyEvent.ACTION_DOWN, keyCode, 0))
        audioManager.dispatchMediaKeyEvent(KeyEvent(now, now, KeyEvent.ACTION_UP, keyCode, 0))
    }

    internal suspend fun pushMediaStateIfChanged(force: Boolean = false) {
        val controller = getActiveController()
        val metadata = controller?.metadata
        val playback = controller?.playbackState

        val maxVol = audioManager.getStreamMaxVolume(AudioManager.STREAM_MUSIC).coerceAtLeast(1)
        val curVol = audioManager.getStreamVolume(AudioManager.STREAM_MUSIC)
        val volumePercent = ((curVol * 100.0) / maxVol).toInt().coerceIn(0, 100)

        val isPlaying = playback?.state == PlaybackState.STATE_PLAYING
        val title = metadata?.getString(MediaMetadata.METADATA_KEY_TITLE).orEmpty()
        val artist = metadata?.getString(MediaMetadata.METADATA_KEY_ARTIST).orEmpty()
        val album = metadata?.getString(MediaMetadata.METADATA_KEY_ALBUM).orEmpty()
        val durationMs = metadata?.getLong(MediaMetadata.METADATA_KEY_DURATION) ?: 0L
        val positionMs = playback?.position ?: 0L
        val pkg = controller?.packageName.orEmpty()
        val appName = if (pkg.isNotBlank()) {
            runCatching {
                val info = appContext.packageManager.getApplicationInfo(pkg, 0)
                appContext.packageManager.getApplicationLabel(info).toString()
            }.getOrDefault(pkg)
        } else {
            ""
        }

        val signature = "$isPlaying|$title|$artist|$album|$appName|$volumePercent|${positionMs / 2000}"
        if (!force && signature == lastPushedSignature) return
        lastPushedSignature = signature

        val artworkBitmap = metadata?.getBitmap(MediaMetadata.METADATA_KEY_ALBUM_ART)
            ?: metadata?.getBitmap(MediaMetadata.METADATA_KEY_ART)
        val artworkBase64 = artworkBitmap?.let { encodeArtwork(it) }

        val payload = MediaStatePayload(
            isPlaying = isPlaying,
            title = title,
            artist = artist,
            album = album,
            appName = appName,
            positionMs = positionMs,
            durationMs = durationMs,
            volumePercent = volumePercent,
            artworkBase64 = artworkBase64
        )

        router.send(
            type = MessageTypes.MEDIA_STATE,
            payload = payload,
            serializer = MediaStatePayload.serializer()
        )
    }

    private fun encodeArtwork(bitmap: Bitmap): String? = runCatching {
        val scaled = Bitmap.createScaledBitmap(bitmap, 160, 160, true)
        val baos = ByteArrayOutputStream()
        scaled.compress(Bitmap.CompressFormat.JPEG, 75, baos)
        Base64.encodeToString(baos.toByteArray(), Base64.NO_WRAP)
    }.getOrNull()

    companion object {
        private const val TAG = "MediaAndRemoteModule"
        private const val VOLUME_CHANGED_ACTION = "android.media.VOLUME_CHANGED_ACTION"
    }
}

// MARK: - Jetpack Compose Presentation Remote UI

@Composable
fun PresentationRemoteScreen(module: MediaAndRemoteModule) {
    val state by module.presentationState.collectAsState()

    Column(
        modifier = Modifier
            .fillMaxSize()
            .padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(14.dp)
    ) {
        Text(
            text = "Presentation Remote",
            style = MaterialTheme.typography.headlineSmall
        )
        Text(
            text = "Target: ${state.appName}" + if (state.active) " • Presenting" else "",
            style = MaterialTheme.typography.bodyMedium,
            color = MaterialTheme.colorScheme.onSurfaceVariant
        )

        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            FilledTonalButton(
                modifier = Modifier.weight(1f),
                onClick = { module.sendPresentationAction("start_show") }
            ) { Text("Start Show") }

            OutlinedButton(
                modifier = Modifier.weight(1f),
                onClick = { module.sendPresentationAction("blank_screen") }
            ) { Text("Black Screen") }

            OutlinedButton(
                modifier = Modifier.weight(1f),
                onClick = { module.sendPresentationAction("end_show") }
            ) { Text("End") }
        }

        // Laser Pointer Touchpad
        Box(
            modifier = Modifier
                .fillMaxWidth()
                .weight(1f)
                .clip(RoundedCornerShape(20.dp))
                .background(MaterialTheme.colorScheme.surfaceVariant)
                .pointerInput(Unit) {
                    detectDragGestures(
                        onDragEnd = { module.sendPresentationAction("laser_hide") },
                        onDragCancel = { module.sendPresentationAction("laser_hide") }
                    ) { change, _ ->
                        val nx = (change.position.x / size.width.coerceAtLeast(1)).toDouble().coerceIn(0.0, 1.0)
                        val ny = (change.position.y / size.height.coerceAtLeast(1)).toDouble().coerceIn(0.0, 1.0)
                        module.sendPresentationAction("laser_move", normX = nx, normY = ny)
                    }
                },
            contentAlignment = Alignment.Center
        ) {
            Text(
                text = "Drag here for Mac Laser Pointer",
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
        }

        // Giant Prev / Next Slide Controls
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .height(84.dp),
            horizontalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            FilledTonalButton(
                modifier = Modifier
                    .weight(1f)
                    .fillMaxSize(),
                shape = RoundedCornerShape(18.dp),
                onClick = { module.sendPresentationAction("prev_slide") }
            ) {
                Text("Previous", style = MaterialTheme.typography.titleMedium)
            }
            Button(
                modifier = Modifier
                    .weight(1.4f)
                    .fillMaxSize(),
                shape = RoundedCornerShape(18.dp),
                onClick = { module.sendPresentationAction("next_slide") }
            ) {
                Text("Next Slide", style = MaterialTheme.typography.titleLarge)
            }
        }
        Spacer(modifier = Modifier.height(4.dp))
    }
}
