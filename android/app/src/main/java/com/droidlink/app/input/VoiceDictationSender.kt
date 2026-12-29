// Built with DroidLink by Vaibhav Tripathi.
package com.droidlink.app.input

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import androidx.annotation.Keep
import androidx.core.content.ContextCompat
import com.droidlink.app.protocol.DroidLinkTransportRouter
import com.droidlink.app.protocol.MessageTypes
import com.droidlink.app.protocol.VoiceDictationChunkPayload
import com.droidlink.app.protocol.VoiceDictationStartPayload
import com.droidlink.app.protocol.VoiceDictationStopPayload
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import java.util.Locale
import java.util.UUID
import java.util.concurrent.atomic.AtomicInteger

@Keep
enum class DictationSenderStatus {
    IDLE,
    LISTENING,
    UNAVAILABLE_OFFLINE,
    PERMISSION_REQUIRED,
    ERROR
}

@Keep
data class VoiceDictationSenderState(
    val status: DictationSenderStatus = DictationSenderStatus.IDLE,
    val isListening: Boolean = false,
    val sessionId: String? = null,
    val locale: String = Locale.getDefault().toLanguageTag(),
    val onDeviceAvailable: Boolean = false,
    val interimTranscript: String = "",
    val lastFinalTranscript: String = "",
    val statusMessage: String? = null
)

@Keep
data class DictationChunkDiff(
    val backspaceCount: Int = 0,
    val textToInsert: String = ""
) {
    val isNoOp: Boolean get() = backspaceCount == 0 && textToInsert.isEmpty()
}

/**
 * Pure text sanitization and interim-to-final chunk diffing helper shared by `VoiceDictationSender`
 * and JVM unit tests (`[FEAT-20]`).
 */
object DictationTextSanitizer {
    const val MAX_CHUNK_CHARS: Int = 4096

    fun sanitize(raw: String): String {
        if (raw.isEmpty()) return ""
        val normalized = raw.replace("\r\n", "\n").replace("\r", "\n")
        val sb = StringBuilder(minOf(normalized.length, MAX_CHUNK_CHARS))
        for (ch in normalized) {
            val code = ch.code
            if (code == 0x09 || code == 0x0A || (code >= 0x20 && code != 0x7F)) {
                sb.append(ch)
                if (sb.length >= MAX_CHUNK_CHARS) break
            }
        }
        return sb.toString()
    }

    fun diff(previous: String, next: String): DictationChunkDiff {
        if (previous == next) return DictationChunkDiff()
        val limit = minOf(previous.length, next.length)
        var common = 0
        while (common < limit && previous[common] == next[common]) {
            common++
        }
        return DictationChunkDiff(
            backspaceCount = previous.length - common,
            textToInsert = next.substring(common)
        )
    }
}

/**
 * `[FEAT-20]` Android Voice-to-Mac Live Dictation Sender.
 *
 * - Verifies `RECORD_AUDIO` permission prior to microphone capture.
 * - Enforces zero cloud telemetry by checking `SpeechRecognizer.isOnDeviceRecognitionAvailable`
 *   and instantiating `SpeechRecognizer.createOnDeviceSpeechRecognizer` with `EXTRA_PREFER_OFFLINE = true`.
 *   If on-device speech models are missing, surfaces an explicit offline-unavailable state rather than
 *   uploading voice audio to any cloud endpoint.
 * - Streams monotonic interim (`isFinal = false`) and final (`isFinal = true`) text chunks over mTLS
 *   with clean cancellation on stop or disconnect.
 */
class VoiceDictationSender(
    context: Context,
    private val router: DroidLinkTransportRouter,
    private val scope: CoroutineScope = CoroutineScope(SupervisorJob() + Dispatchers.IO),
    private val onDeviceSupportChecker: (Context) -> Boolean = { ctx ->
        Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
            runCatching { SpeechRecognizer.isOnDeviceRecognitionAvailable(ctx) }.getOrDefault(false)
    },
    private val recordAudioPermissionChecker: (Context) -> Boolean = { ctx ->
        ContextCompat.checkSelfPermission(ctx, Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED
    }
) {
    private val appContext = context.applicationContext
    private val mainHandler = Handler(Looper.getMainLooper())
    private val seqCounter = AtomicInteger(0)

    private val _state = MutableStateFlow(
        VoiceDictationSenderState(
            onDeviceAvailable = onDeviceSupportChecker(appContext)
        )
    )
    val state: StateFlow<VoiceDictationSenderState> = _state.asStateFlow()

    @Volatile private var activeSessionId: String? = null
    @Volatile private var activeTargetDeviceId: String? = null
    @Volatile private var activeLocale: String = Locale.getDefault().toLanguageTag()
    @Volatile private var lastEmittedInterim: String = ""
    @Volatile private var lastEmittedFinal: String = ""
    private var speechRecognizer: SpeechRecognizer? = null

    fun refreshOnDeviceAvailability(): Boolean {
        val available = onDeviceSupportChecker(appContext)
        _state.value = _state.value.copy(onDeviceAvailable = available)
        return available
    }

    fun startDictation(
        locale: String = Locale.getDefault().toLanguageTag(),
        targetDeviceId: String? = null,
        bindPlatformRecognizer: Boolean = true
    ): Boolean {
        if (!recordAudioPermissionChecker(appContext)) {
            _state.value = _state.value.copy(
                status = DictationSenderStatus.PERMISSION_REQUIRED,
                isListening = false,
                statusMessage = "Microphone permission (RECORD_AUDIO) is required for Voice-to-Mac dictation."
            )
            return false
        }

        val offlineReady = refreshOnDeviceAvailability()
        if (!offlineReady) {
            _state.value = _state.value.copy(
                status = DictationSenderStatus.UNAVAILABLE_OFFLINE,
                isListening = false,
                statusMessage = "On-device offline speech recognition is unavailable on this device (cloud dictation disabled for privacy)."
            )
            return false
        }

        val sessionId = UUID.randomUUID().toString()
        activeSessionId = sessionId
        activeTargetDeviceId = targetDeviceId
        activeLocale = locale.ifBlank { Locale.getDefault().toLanguageTag() }
        seqCounter.set(0)
        lastEmittedInterim = ""
        lastEmittedFinal = ""

        _state.value = VoiceDictationSenderState(
            status = DictationSenderStatus.LISTENING,
            isListening = true,
            sessionId = sessionId,
            locale = activeLocale,
            onDeviceAvailable = true,
            interimTranscript = "",
            lastFinalTranscript = "",
            statusMessage = "Listening on-device ($activeLocale)…"
        )

        scope.launch {
            runCatching {
                router.send(
                    type = MessageTypes.VOICE_DICTATION_START,
                    payload = VoiceDictationStartPayload(
                        sessionId = sessionId,
                        locale = activeLocale,
                        autoPunctuate = true,
                        insertMode = "type_active_field"
                    ),
                    serializer = VoiceDictationStartPayload.serializer(),
                    targetDeviceId = targetDeviceId
                )
            }
        }

        if (bindPlatformRecognizer) {
            startOnDeviceRecognizer(sessionId, activeLocale)
        }
        return true
    }

    /**
     * Emits a sanitized interim or final recognition result over mTLS with monotonic `seq`.
     * Deduplicates unchanged consecutive interim partials.
     */
    fun emitRecognizedText(
        rawText: String,
        isFinal: Boolean,
        confidence: Double? = null
    ): VoiceDictationChunkPayload? {
        val sessionId = activeSessionId ?: return null
        val sanitized = DictationTextSanitizer.sanitize(rawText)
        if (sanitized.isEmpty()) return null
        if (!isFinal && sanitized == lastEmittedInterim) return null

        val seq = seqCounter.incrementAndGet()
        if (isFinal) {
            lastEmittedInterim = ""
            lastEmittedFinal = sanitized
            _state.value = _state.value.copy(
                interimTranscript = "",
                lastFinalTranscript = sanitized
            )
        } else {
            lastEmittedInterim = sanitized
            _state.value = _state.value.copy(
                interimTranscript = sanitized
            )
        }

        val payload = VoiceDictationChunkPayload(
            sessionId = sessionId,
            seq = seq,
            text = sanitized,
            isFinal = isFinal,
            confidence = confidence,
            locale = activeLocale
        )
        val target = activeTargetDeviceId
        scope.launch {
            runCatching {
                router.send(
                    type = MessageTypes.VOICE_DICTATION_CHUNK,
                    payload = payload,
                    serializer = VoiceDictationChunkPayload.serializer(),
                    targetDeviceId = target
                )
            }
        }
        return payload
    }

    fun stopDictation(reason: String = "user_stopped", notifyMac: Boolean = true) {
        val sessionId = activeSessionId
        val target = activeTargetDeviceId
        val finalPending = lastEmittedInterim.takeIf { it.isNotBlank() }

        activeSessionId = null
        activeTargetDeviceId = null
        lastEmittedInterim = ""
        destroyRecognizerOnMain()

        _state.value = _state.value.copy(
            status = DictationSenderStatus.IDLE,
            isListening = false,
            sessionId = null,
            interimTranscript = "",
            statusMessage = if (reason == "user_stopped") "Dictation stopped" else reason
        )

        if (notifyMac && sessionId != null) {
            scope.launch {
                runCatching {
                    router.send(
                        type = MessageTypes.VOICE_DICTATION_STOP,
                        payload = VoiceDictationStopPayload(
                            sessionId = sessionId,
                            finalText = finalPending,
                            reason = reason
                        ),
                        serializer = VoiceDictationStopPayload.serializer(),
                        targetDeviceId = target
                    )
                }
            }
        }
    }

    fun onDisconnected() {
        if (activeSessionId != null || _state.value.isListening) {
            stopDictation(reason = "Disconnected from Mac", notifyMac = false)
        }
    }

    private fun startOnDeviceRecognizer(sessionId: String, locale: String) {
        mainHandler.post {
            if (activeSessionId != sessionId) return@post
            runCatching {
                destroyRecognizerLocked()
                val recognizer = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                    SpeechRecognizer.createOnDeviceSpeechRecognizer(appContext)
                } else {
                    SpeechRecognizer.createSpeechRecognizer(appContext)
                }
                recognizer.setRecognitionListener(object : RecognitionListener {
                    override fun onReadyForSpeech(params: Bundle?) {}
                    override fun onBeginningOfSpeech() {}
                    override fun onRmsChanged(rmsdB: Float) {}
                    override fun onBufferReceived(buffer: ByteArray?) {}
                    override fun onEndOfSpeech() {}

                    override fun onError(error: Int) {
                        if (activeSessionId != sessionId) return
                        // Restart cleanly on benign no-match / speech-timeout while user keeps dictation active.
                        if (error == SpeechRecognizer.ERROR_NO_MATCH || error == SpeechRecognizer.ERROR_SPEECH_TIMEOUT) {
                            launchRecognizerIntentLocked(recognizer, locale)
                        } else {
                            stopDictation(reason = "On-device speech error ($error)", notifyMac = true)
                        }
                    }

                    override fun onResults(results: Bundle?) {
                        if (activeSessionId != sessionId) return
                        val matches = results?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
                        val scores = results?.getFloatArray(SpeechRecognizer.CONFIDENCE_SCORES)
                        val text = matches?.firstOrNull().orEmpty()
                        val conf = scores?.firstOrNull()?.toDouble()
                        if (text.isNotBlank()) {
                            emitRecognizedText(text, isFinal = true, confidence = conf)
                        }
                        // Continuous dictation: re-arm listener until user taps Stop or disconnects.
                        if (activeSessionId == sessionId) {
                            launchRecognizerIntentLocked(recognizer, locale)
                        }
                    }

                    override fun onPartialResults(partialResults: Bundle?) {
                        if (activeSessionId != sessionId) return
                        val text = partialResults?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
                            ?.firstOrNull()
                            .orEmpty()
                        if (text.isNotBlank()) {
                            emitRecognizedText(text, isFinal = false)
                        }
                    }

                    override fun onEvent(eventType: Int, params: Bundle?) {}
                })
                speechRecognizer = recognizer
                launchRecognizerIntentLocked(recognizer, locale)
            }.onFailure { err ->
                stopDictation(reason = err.message ?: "Failed to start on-device speech recognizer", notifyMac = true)
            }
        }
    }

    private fun launchRecognizerIntentLocked(recognizer: SpeechRecognizer, locale: String) {
        val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
            putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
            putExtra(RecognizerIntent.EXTRA_LANGUAGE, locale)
            putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, true)
            putExtra(RecognizerIntent.EXTRA_PREFER_OFFLINE, true)
            putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, 1)
        }
        recognizer.startListening(intent)
    }

    private fun destroyRecognizerOnMain() {
        if (Looper.myLooper() == Looper.getMainLooper()) {
            destroyRecognizerLocked()
        } else {
            mainHandler.post { destroyRecognizerLocked() }
        }
    }

    private fun destroyRecognizerLocked() {
        runCatching {
            speechRecognizer?.cancel()
            speechRecognizer?.destroy()
        }
        speechRecognizer = null
    }
}
