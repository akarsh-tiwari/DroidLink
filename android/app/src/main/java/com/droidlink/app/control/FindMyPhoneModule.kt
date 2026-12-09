package com.droidlink.app.control

import android.content.Context
import android.content.Intent
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraManager
import android.media.AudioAttributes
import android.media.AudioManager
import android.media.MediaPlayer
import android.media.RingtoneManager
import android.os.BatteryManager
import android.os.Build
import android.os.Bundle
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.droidlink.app.protocol.DroidLinkFeatureModule
import com.droidlink.app.protocol.DroidLinkTransportRouter
import com.droidlink.app.protocol.FindPhoneAckPayload
import com.droidlink.app.protocol.FindPhoneRingPayload
import com.droidlink.app.protocol.FindPhoneStopPayload
import com.droidlink.app.protocol.MessageTypes
import com.droidlink.app.protocol.ProtocolCodec
import com.droidlink.app.protocol.RawWireEnvelope
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch

/**
 * Triggers max-volume alarm (USAGE_ALARM bypasses Silent/DND), rear flashlight strobe,
 * and launches a full-screen lockscreen-visible stop UI when triggered from Mac.
 */
class FindMyPhoneModule(
    context: Context,
    private val router: DroidLinkTransportRouter
) : DroidLinkFeatureModule {

    private val appContext = context.applicationContext
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val audioManager = appContext.getSystemService(Context.AUDIO_SERVICE) as AudioManager
    private val cameraManager = appContext.getSystemService(Context.CAMERA_SERVICE) as CameraManager

    override val handledTypes: Set<String> = setOf(
        MessageTypes.FIND_PHONE_RING,
        MessageTypes.FIND_PHONE_STOP
    )

    private var mediaPlayer: MediaPlayer? = null
    private var strobeJob: Job? = null
    private var autoStopJob: Job? = null
    private var previousAlarmVolume: Int? = null
    private var torchCameraId: String? = null

    @Volatile
    private var isRinging: Boolean = false

    @Volatile
    private var lastRequesterDeviceId: String? = null

    init {
        FindMyPhoneBridge.attach(this)
    }

    override suspend fun handle(envelope: RawWireEnvelope) {
        when (envelope.type) {
            MessageTypes.FIND_PHONE_RING -> {
                val req = ProtocolCodec.decodePayload(envelope, FindPhoneRingPayload.serializer())
                lastRequesterDeviceId = envelope.deviceId
                startRinging(req, requesterDeviceId = envelope.deviceId)
            }

            MessageTypes.FIND_PHONE_STOP -> {
                stopRinging(notifyMac = false, reason = "Stopped by Mac")
            }
        }
    }

    @Synchronized
    fun startRinging(req: FindPhoneRingPayload, requesterDeviceId: String?) {
        stopRingingInternal()
        isRinging = true

        // 1. Override alarm volume to max (AudioAttributes.USAGE_ALARM bypasses Silent/DND)
        if (req.maxVolume) {
            previousAlarmVolume = audioManager.getStreamVolume(AudioManager.STREAM_ALARM)
            val maxVol = audioManager.getStreamMaxVolume(AudioManager.STREAM_ALARM)
            runCatching {
                audioManager.setStreamVolume(AudioManager.STREAM_ALARM, maxVol, 0)
            }
        }

        // 2. Start looping loud alarm audio
        val alarmUri = RingtoneManager.getDefaultUri(RingtoneManager.TYPE_ALARM)
            ?: RingtoneManager.getDefaultUri(RingtoneManager.TYPE_RINGTONE)
        runCatching {
            val player = MediaPlayer().apply {
                setAudioAttributes(
                    AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_ALARM)
                        .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                        .build()
                )
                setDataSource(appContext, alarmUri)
                isLooping = true
                prepare()
                start()
            }
            mediaPlayer = player
        }

        // 3. Strobe rear flashlight if requested
        if (req.flashTorch) {
            startTorchStrobe()
        }

        // 4. Launch full-screen stop button Activity over lockscreen
        val intent = Intent(appContext, FindMyPhoneAlertActivity::class.java).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
            putExtra(FindMyPhoneAlertActivity.EXTRA_MESSAGE, req.message ?: "DroidLink Find My Phone")
        }
        runCatching { appContext.startActivity(intent) }

        // 5. Auto-stop timeout
        val durationSec = req.durationSeconds.coerceIn(5, 300)
        autoStopJob = scope.launch {
            delay(durationSec * 1_000L)
            stopRinging(notifyMac = true, reason = "Timeout elapsed")
        }

        // 6. Send ACK back to Mac
        scope.launch {
            router.send(
                type = MessageTypes.FIND_PHONE_ACK,
                payload = FindPhoneAckPayload(ringing = true, batteryLevel = currentBatteryPercent()),
                serializer = FindPhoneAckPayload.serializer(),
                targetDeviceId = requesterDeviceId
            )
        }
    }

    fun stopRinging(notifyMac: Boolean = true, reason: String = "Stopped on phone") {
        val wasRinging = isRinging
        stopRingingInternal()
        FindMyPhoneBridge.closeAlertActivity()

        if (notifyMac && wasRinging) {
            val target = lastRequesterDeviceId
            scope.launch {
                router.send(
                    type = MessageTypes.FIND_PHONE_STOP,
                    payload = FindPhoneStopPayload(reason = reason),
                    serializer = FindPhoneStopPayload.serializer(),
                    targetDeviceId = target
                )
                router.send(
                    type = MessageTypes.FIND_PHONE_ACK,
                    payload = FindPhoneAckPayload(ringing = false, batteryLevel = currentBatteryPercent()),
                    serializer = FindPhoneAckPayload.serializer(),
                    targetDeviceId = target
                )
            }
        }
    }

    @Synchronized
    private fun stopRingingInternal() {
        isRinging = false
        autoStopJob?.cancel()
        autoStopJob = null

        strobeJob?.cancel()
        strobeJob = null
        setTorchSafe(false)

        mediaPlayer?.let { player ->
            runCatching {
                if (player.isPlaying) player.stop()
                player.release()
            }
        }
        mediaPlayer = null

        previousAlarmVolume?.let { prev ->
            runCatching { audioManager.setStreamVolume(AudioManager.STREAM_ALARM, prev, 0) }
        }
        previousAlarmVolume = null
    }

    private fun startTorchStrobe() {
        torchCameraId = findRearFlashCameraId() ?: return
        strobeJob = scope.launch {
            var on = false
            while (isActive && isRinging) {
                on = !on
                setTorchSafe(on)
                delay(220)
            }
            setTorchSafe(false)
        }
    }

    private fun findRearFlashCameraId(): String? = runCatching {
        cameraManager.cameraIdList.firstOrNull { id ->
            val chars = cameraManager.getCameraCharacteristics(id)
            val hasFlash = chars.get(CameraCharacteristics.FLASH_INFO_AVAILABLE) == true
            val lensFacing = chars.get(CameraCharacteristics.LENS_FACING)
            hasFlash && lensFacing == CameraCharacteristics.LENS_FACING_BACK
        }
    }.getOrNull()

    private fun setTorchSafe(enabled: Boolean) {
        val id = torchCameraId ?: return
        runCatching { cameraManager.setTorchMode(id, enabled) }
    }

    private fun currentBatteryPercent(): Int? = runCatching {
        val bm = appContext.getSystemService(Context.BATTERY_SERVICE) as BatteryManager
        bm.getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY).takeIf { it in 0..100 }
    }.getOrNull()
}

object FindMyPhoneBridge {
    @Volatile
    private var module: FindMyPhoneModule? = null

    @Volatile
    private var activeActivity: FindMyPhoneAlertActivity? = null

    fun attach(m: FindMyPhoneModule) {
        module = m
    }

    fun registerActivity(activity: FindMyPhoneAlertActivity?) {
        activeActivity = activity
    }

    fun userTappedStop() {
        module?.stopRinging(notifyMac = true, reason = "Found by user on Android")
    }

    fun closeAlertActivity() {
        activeActivity?.runOnUiThread {
            activeActivity?.finish()
        }
    }
}

class FindMyPhoneAlertActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        FindMyPhoneBridge.registerActivity(this)

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
            setShowWhenLocked(true)
            setTurnScreenOn(true)
        } else {
            @Suppress("DEPRECATION")
            window.addFlags(
                WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED or
                    WindowManager.LayoutParams.FLAG_TURN_SCREEN_ON
            )
        }
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)

        val message = intent.getStringExtra(EXTRA_MESSAGE) ?: "Your Mac is ringing this phone"

        setContent {
            MaterialTheme {
                Column(
                    modifier = Modifier
                        .fillMaxSize()
                        .background(Color(0xFFB91C1C))
                        .padding(32.dp),
                    verticalArrangement = Arrangement.Center,
                    horizontalAlignment = Alignment.CenterHorizontally
                ) {
                    Text(
                        text = "FIND MY PHONE",
                        color = Color.White,
                        fontSize = 32.sp,
                        fontWeight = FontWeight.Black
                    )
                    Spacer(modifier = Modifier.height(16.dp))
                    Text(
                        text = message,
                        color = Color.White.copy(alpha = 0.9f),
                        style = MaterialTheme.typography.titleMedium
                    )
                    Spacer(modifier = Modifier.height(48.dp))
                    Button(
                        onClick = {
                            FindMyPhoneBridge.userTappedStop()
                            finish()
                        },
                        modifier = Modifier
                            .fillMaxWidth()
                            .height(84.dp),
                        shape = RoundedCornerShape(24.dp),
                        colors = ButtonDefaults.buttonColors(
                            containerColor = Color.White,
                            contentColor = Color(0xFFB91C1C)
                        )
                    ) {
                        Text(
                            text = "STOP ALARM",
                            fontSize = 24.sp,
                            fontWeight = FontWeight.Bold
                        )
                    }
                }
            }
        }
    }

    override fun onDestroy() {
        FindMyPhoneBridge.registerActivity(null)
        super.onDestroy()
    }

    companion object {
        const val EXTRA_MESSAGE = "extra_message"
    }
}
