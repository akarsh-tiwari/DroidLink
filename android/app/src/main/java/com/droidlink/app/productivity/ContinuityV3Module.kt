package com.droidlink.app.productivity

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import com.droidlink.app.protocol.DroidLinkFeatureModule
import com.droidlink.app.protocol.DroidLinkTransportRouter
import com.droidlink.app.protocol.FocusTimerSyncPayload
import com.droidlink.app.protocol.HandoffActivityPayload
import com.droidlink.app.protocol.HandoffResumePayload
import com.droidlink.app.protocol.MacActionExecPayload
import com.droidlink.app.protocol.MacActionResultPayload
import com.droidlink.app.protocol.MessageTypes
import com.droidlink.app.protocol.OtpCodeBridgePayload
import com.droidlink.app.protocol.ProtocolCodec
import com.droidlink.app.protocol.RawWireEnvelope
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import java.util.UUID

/**
 * Strict allowlist of safe Mac Quick Actions that Android/iOS peers can trigger over mTLS.
 * Arbitrary shell strings are never accepted or executed.
 */
enum class MacRemoteActionKind(val wireValue: String, val label: String) {
    LOCK_SCREEN("lock_screen", "Lock Mac"),
    SLEEP_DISPLAY("sleep_display", "Sleep Display"),
    TOGGLE_CAFFEINE("toggle_caffeine", "Keep Awake"),
    CAPTURE_SCREENSHOT("capture_screenshot", "Mac Screenshot"),
    TOGGLE_MUTE("toggle_mute", "Mute Audio"),
    TOGGLE_DARK_MODE("toggle_dark_mode", "Dark Mode"),
    OPEN_CLIPBOARD_URL("open_clipboard_url", "Open Link");

    companion object {
        fun fromWire(value: String?): MacRemoteActionKind? =
            entries.firstOrNull { it.wireValue.equals(value?.trim(), ignoreCase = true) }

        fun isAllowed(value: String?): Boolean = fromWire(value) != null
    }
}

/**
 * High-precision local 2FA / OTP code extractor.
 * Requires explicit verification context keywords to avoid false positives on prices,
 * years, order numbers, or phone numbers.
 */
object OtpCodeExtractor {
    private val CONTEXT_KEYWORDS = listOf(
        "verification", "verify", "otp", "one-time", "one time", "passcode",
        "security code", "login code", "sign-in", "sign in", "2fa",
        "authentication", "confirm", "confirmation code", "use code", "your code",
        "access code", "pin code", "secret code", "g-"
    )

    // Matches "G-123456" (Google SMS OTP format)
    private val GOOGLE_OTP_REGEX = Regex("""\bG-(\d{6})\b""", RegexOption.IGNORE_CASE)

    // Matches 6-digit split codes like "123-456" or "123 456" near context
    private val SPLIT_SIX_REGEX = Regex("""(?<![\d$₹€£.,])\b(\d{3})[\s-](\d{3})\b(?![\d%]|[.,]\d)""")

    // Matches contiguous 4 to 8 digit codes not preceded by currency symbols or decimal numbers
    private val CONTIGUOUS_CODE_REGEX = Regex("""(?<![\d$₹€£#])(?<!\d[.,])\b(\d{4,8})\b(?![\d%]|[.,]\d)""")

    private val LIKELY_YEAR_RANGE = 1990..2035

    fun extract(text: String?): String? {
        if (text.isNullOrBlank()) return null
        val normalized = text.trim()
        val lower = normalized.lowercase()

        GOOGLE_OTP_REGEX.find(normalized)?.let { match ->
            return match.groupValues[1]
        }

        val hasContext = CONTEXT_KEYWORDS.any { lower.contains(it) }
        if (!hasContext) return null

        SPLIT_SIX_REGEX.find(normalized)?.let { match ->
            return match.groupValues[1] + match.groupValues[2]
        }

        val candidates = CONTIGUOUS_CODE_REGEX.findAll(normalized)
            .map { it.groupValues[1] }
            .filter { candidate ->
                // Filter out plain 4-digit calendar years unless no better candidate exists
                if (candidate.length == 4) {
                    val asInt = candidate.toIntOrNull()
                    asInt == null || asInt !in LIKELY_YEAR_RANGE
                } else {
                    true
                }
            }
            .toList()

        // Prefer 6-digit codes (most common TOTP/SMS length), then 8, then 5/4
        return candidates.firstOrNull { it.length == 6 }
            ?: candidates.firstOrNull { it.length == 8 }
            ?: candidates.firstOrNull { it.length == 5 }
            ?: candidates.firstOrNull()
    }
}

data class ContinuityV3UiState(
    val incomingHandoff: HandoffActivityPayload? = null,
    val lastSentHandoffTitle: String? = null,
    val focusTimer: FocusTimerSyncPayload = FocusTimerSyncPayload(
        sessionId = "idle",
        label = "Deep Focus",
        phase = "idle",
        durationSeconds = 1500,
        remainingSeconds = 1500,
        isRunning = false,
        autoDndEnabled = true
    ),
    val otpBridgeEnabled: Boolean = true,
    val lastBridgedOtpSender: String? = null,
    val lastBridgedOtpExpiresAtMs: Long = 0L,
    val macCaffeineActive: Boolean = false,
    val macMuted: Boolean = false,
    val macDarkModeEnabled: Boolean? = null,
    val lastMacActionMessage: String? = null
)

/**
 * DroidLink v3.0.0 Continuity & Productivity Engine:
 * - Cross-Device Handoff (Browser URL & Text Draft continuation with 5-minute TTL)
 * - Allowlisted Mac Quick Actions (Lock, Sleep, Caffeine, Screenshot, Mute, Dark Mode)
 * - Smart Ephemeral 2FA / OTP Code Bridge (local regex extraction -> 90s TTL mTLS push to Mac)
 * - Bidirectional Shared Focus / Pomodoro Timer with optional synced DND
 */
class ContinuityV3Module(
    context: Context,
    private val router: DroidLinkTransportRouter,
    private val onAutoDndToggle: (Boolean) -> Unit = {}
) : DroidLinkFeatureModule {

    private val appContext = context.applicationContext
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val prefs = appContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
    private val clipboardManager = appContext.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager

    override val handledTypes: Set<String> = setOf(
        MessageTypes.HANDOFF_ACTIVITY,
        MessageTypes.HANDOFF_RESUME,
        MessageTypes.MAC_ACTION_RESULT,
        MessageTypes.FOCUS_TIMER_SYNC
    )

    private val _uiState = MutableStateFlow(
        ContinuityV3UiState(
            otpBridgeEnabled = prefs.getBoolean(KEY_OTP_BRIDGE_ENABLED, true)
        )
    )
    val uiState: StateFlow<ContinuityV3UiState> = _uiState.asStateFlow()

    private var timerJob: Job? = null
    @Volatile
    private var lastOtpSignature: String? = null
    @Volatile
    private var lastOtpSentAtMs: Long = 0L

    private val localDeviceName: String
        get() = "${Build.MANUFACTURER} ${Build.MODEL}".trim().ifEmpty { "Android Phone" }

    // MARK: - Cross-Device Handoff

    fun broadcastHandoffUrl(url: String, title: String? = null) {
        val cleanUrl = url.trim()
        if (!cleanUrl.startsWith("http://", ignoreCase = true) &&
            !cleanUrl.startsWith("https://", ignoreCase = true)
        ) {
            return
        }
        val derivedTitle = title?.trim().takeUnless { it.isNullOrEmpty() }
            ?: runCatching { Uri.parse(cleanUrl).host?.removePrefix("www.") }.getOrNull()
            ?: "Web Page"

        val payload = HandoffActivityPayload(
            activityId = UUID.randomUUID().toString(),
            kind = "browser_url",
            title = derivedTitle,
            url = cleanUrl,
            textSnippet = null,
            sourceDeviceName = localDeviceName,
            sourcePlatform = "android",
            expiresAtMs = System.currentTimeMillis() + HANDOFF_TTL_MS
        )
        _uiState.update { it.copy(lastSentHandoffTitle = derivedTitle) }
        scope.launch {
            router.send(
                type = MessageTypes.HANDOFF_ACTIVITY,
                payload = payload,
                serializer = HandoffActivityPayload.serializer()
            )
        }
    }

    fun broadcastHandoffFromClipboard(): Boolean {
        val clip = runCatching { clipboardManager.primaryClip }.getOrNull() ?: return false
        if (clip.itemCount <= 0) return false
        val text = clip.getItemAt(0).coerceToText(appContext)?.toString()?.trim() ?: return false
        if (text.isBlank()) return false

        return if (text.startsWith("http://", ignoreCase = true) || text.startsWith("https://", ignoreCase = true)) {
            broadcastHandoffUrl(text)
            true
        } else {
            val title = text.lines().firstOrNull()?.take(48).orEmpty().ifEmpty { "Text Draft" }
            val payload = HandoffActivityPayload(
                activityId = UUID.randomUUID().toString(),
                kind = "text_draft",
                title = title,
                url = null,
                textSnippet = text.take(4000),
                sourceDeviceName = localDeviceName,
                sourcePlatform = "android",
                expiresAtMs = System.currentTimeMillis() + HANDOFF_TTL_MS
            )
            _uiState.update { it.copy(lastSentHandoffTitle = title) }
            scope.launch {
                router.send(
                    type = MessageTypes.HANDOFF_ACTIVITY,
                    payload = payload,
                    serializer = HandoffActivityPayload.serializer()
                )
            }
            true
        }
    }

    fun resumeIncomingHandoff() {
        val activity = _uiState.value.incomingHandoff ?: return
        val now = System.currentTimeMillis()
        if (activity.expiresAtMs <= now) {
            _uiState.update { it.copy(incomingHandoff = null) }
            return
        }

        val url = activity.url?.trim()
        if (!url.isNullOrEmpty() && (url.startsWith("http://", true) || url.startsWith("https://", true))) {
            val intent = Intent(Intent.ACTION_VIEW, Uri.parse(url)).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            runCatching { appContext.startActivity(intent) }
        } else if (!activity.textSnippet.isNullOrBlank()) {
            runCatching {
                clipboardManager.setPrimaryClip(ClipData.newPlainText("DroidLink Handoff", activity.textSnippet))
            }
        }

        _uiState.update { it.copy(incomingHandoff = null) }
        scope.launch {
            router.send(
                type = MessageTypes.HANDOFF_RESUME,
                payload = HandoffResumePayload(
                    activityId = activity.activityId,
                    accepted = true,
                    targetPlatform = "android"
                ),
                serializer = HandoffResumePayload.serializer()
            )
        }
    }

    fun dismissIncomingHandoff() {
        _uiState.update { it.copy(incomingHandoff = null) }
    }

    // MARK: - Mac Quick Actions

    fun triggerMacAction(kind: MacRemoteActionKind, argument: String? = null) {
        val actionId = UUID.randomUUID().toString()
        scope.launch {
            router.send(
                type = MessageTypes.MAC_ACTION_EXEC,
                payload = MacActionExecPayload(
                    actionId = actionId,
                    actionKind = kind.wireValue,
                    argument = argument
                ),
                serializer = MacActionExecPayload.serializer()
            )
        }
    }

    // MARK: - Smart 2FA OTP Bridge

    fun setOtpBridgeEnabled(enabled: Boolean) {
        prefs.edit().putBoolean(KEY_OTP_BRIDGE_ENABLED, enabled).apply()
        _uiState.update { it.copy(otpBridgeEnabled = enabled) }
    }

    /**
     * Inspects incoming SMS or notification body locally for a verification code and bridges it
     * ephemerally (90s TTL, never saved to clipboard history) to the connected Mac over mTLS.
     */
    fun inspectNotificationForOtp(sender: String, appName: String, body: String): Boolean {
        if (!_uiState.value.otpBridgeEnabled) return false
        val code = OtpCodeExtractor.extract(body) ?: return false
        val now = System.currentTimeMillis()
        val sig = "$sender|$code"
        if (sig == lastOtpSignature && (now - lastOtpSentAtMs) < 30_000L) {
            return false
        }
        lastOtpSignature = sig
        lastOtpSentAtMs = now

        val expiresAt = now + OTP_TTL_MS
        val payload = OtpCodeBridgePayload(
            otpId = UUID.randomUUID().toString(),
            code = code,
            sender = sender.ifBlank { appName },
            appName = appName.ifBlank { "Messages" },
            receivedAtMs = now,
            expiresAtMs = expiresAt
        )
        _uiState.update {
            it.copy(
                lastBridgedOtpSender = payload.sender,
                lastBridgedOtpExpiresAtMs = expiresAt
            )
        }
        scope.launch {
            router.send(
                type = MessageTypes.OTP_CODE_BRIDGE,
                payload = payload,
                serializer = OtpCodeBridgePayload.serializer()
            )
        }
        return true
    }

    // MARK: - Shared Focus / Pomodoro Timer

    fun startFocusSession(
        durationMinutes: Int = 25,
        label: String = "Deep Focus",
        phase: String = "focus",
        autoDnd: Boolean = true
    ) {
        val totalSec = (durationMinutes.coerceIn(1, 180)) * 60
        val payload = FocusTimerSyncPayload(
            sessionId = UUID.randomUUID().toString(),
            label = label,
            phase = phase,
            durationSeconds = totalSec,
            remainingSeconds = totalSec,
            isRunning = true,
            updatedAtMs = System.currentTimeMillis(),
            autoDndEnabled = autoDnd
        )
        applyFocusTimerState(payload, broadcast = true)
    }

    fun toggleFocusTimerPause() {
        val current = _uiState.value.focusTimer
        if (current.phase == "idle" || current.remainingSeconds <= 0) {
            startFocusSession()
            return
        }
        val next = current.copy(
            isRunning = !current.isRunning,
            updatedAtMs = System.currentTimeMillis()
        )
        applyFocusTimerState(next, broadcast = true)
    }

    fun resetFocusTimer() {
        val current = _uiState.value.focusTimer
        val reset = FocusTimerSyncPayload(
            sessionId = current.sessionId,
            label = "Deep Focus",
            phase = "idle",
            durationSeconds = 1500,
            remainingSeconds = 1500,
            isRunning = false,
            updatedAtMs = System.currentTimeMillis(),
            autoDndEnabled = current.autoDndEnabled
        )
        applyFocusTimerState(reset, broadcast = true)
    }

    fun stopAll() {
        timerJob?.cancel()
        timerJob = null
    }

    private fun applyFocusTimerState(state: FocusTimerSyncPayload, broadcast: Boolean) {
        _uiState.update { it.copy(focusTimer = state) }

        if (state.autoDndEnabled) {
            onAutoDndToggle(state.isRunning && state.phase == "focus")
        }

        timerJob?.cancel()
        if (state.isRunning && state.remainingSeconds > 0) {
            timerJob = scope.launch {
                while (isActive) {
                    delay(1_000L)
                    var finished = false
                    _uiState.update { ui ->
                        val cur = ui.focusTimer
                        if (!cur.isRunning) return@update ui
                        val nextRem = (cur.remainingSeconds - 1).coerceAtLeast(0)
                        if (nextRem == 0) {
                            finished = true
                            ui.copy(
                                focusTimer = cur.copy(
                                    remainingSeconds = 0,
                                    isRunning = false,
                                    updatedAtMs = System.currentTimeMillis()
                                )
                            )
                        } else {
                            ui.copy(
                                focusTimer = cur.copy(
                                    remainingSeconds = nextRem,
                                    updatedAtMs = System.currentTimeMillis()
                                )
                            )
                        }
                    }
                    if (finished) {
                        val done = _uiState.value.focusTimer
                        if (done.autoDndEnabled) {
                            onAutoDndToggle(false)
                        }
                        router.send(
                            type = MessageTypes.FOCUS_TIMER_SYNC,
                            payload = done,
                            serializer = FocusTimerSyncPayload.serializer()
                        )
                        break
                    }
                }
            }
        }

        if (broadcast) {
            scope.launch {
                router.send(
                    type = MessageTypes.FOCUS_TIMER_SYNC,
                    payload = state,
                    serializer = FocusTimerSyncPayload.serializer()
                )
            }
        }
    }

    // MARK: - DroidLinkFeatureModule

    override suspend fun handle(envelope: RawWireEnvelope) {
        when (envelope.type) {
            MessageTypes.HANDOFF_ACTIVITY -> {
                val activity = ProtocolCodec.decodePayload(envelope, HandoffActivityPayload.serializer())
                if (activity.expiresAtMs > System.currentTimeMillis()) {
                    _uiState.update { it.copy(incomingHandoff = activity) }
                }
            }

            MessageTypes.HANDOFF_RESUME -> {
                val ack = ProtocolCodec.decodePayload(envelope, HandoffResumePayload.serializer())
                if (ack.accepted) {
                    _uiState.update { it.copy(lastSentHandoffTitle = null) }
                }
            }

            MessageTypes.MAC_ACTION_RESULT -> {
                val res = ProtocolCodec.decodePayload(envelope, MacActionResultPayload.serializer())
                _uiState.update { current ->
                    current.copy(
                        macCaffeineActive = res.caffeineActive ?: current.macCaffeineActive,
                        macMuted = res.muted ?: current.macMuted,
                        macDarkModeEnabled = res.darkModeEnabled ?: current.macDarkModeEnabled,
                        lastMacActionMessage = res.message
                    )
                }
            }

            MessageTypes.FOCUS_TIMER_SYNC -> {
                val remote = ProtocolCodec.decodePayload(envelope, FocusTimerSyncPayload.serializer())
                applyFocusTimerState(remote, broadcast = false)
            }
        }
    }

    companion object {
        private const val PREFS_NAME = "droidlink_continuity_v3"
        private const val KEY_OTP_BRIDGE_ENABLED = "otp_bridge_enabled"
        private const val HANDOFF_TTL_MS = 300_000L // 5 minutes
        private const val OTP_TTL_MS = 90_000L      // 90 seconds ephemeral TTL
    }
}
