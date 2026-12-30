package com.droidlink.app.productivity

import android.content.Context
import android.content.Intent
import android.net.Uri
import com.droidlink.app.protocol.BrowserTabAckPayload
import com.droidlink.app.protocol.BrowserTabHandoffPayload
import com.droidlink.app.protocol.DroidLinkFeatureModule
import com.droidlink.app.protocol.DroidLinkTransportRouter
import com.droidlink.app.protocol.MessageTypes
import com.droidlink.app.protocol.OtpAutofillRequestPayload
import com.droidlink.app.protocol.OtpAutofillResultPayload
import com.droidlink.app.protocol.OtpCodeBridgePayload
import com.droidlink.app.protocol.ProtocolCodec
import com.droidlink.app.protocol.RawWireEnvelope
import com.droidlink.app.sync.OfflineQueueEngine
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import java.net.URI
import java.util.UUID

data class ParsedOtpCandidate(
    val otpId: String = UUID.randomUUID().toString(),
    val code: String,
    val sender: String,
    val domainHint: String? = null,
    val isBankingOrUpi: Boolean = false,
    val receivedAtMs: Long = System.currentTimeMillis(),
    val expiresAtMs: Long = receivedAtMs + SmartOtpParser.DEFAULT_OTP_TTL_MS
)

/**
 * `[FEAT-19]` Pure SMS/Notification OTP parser with banking/UPI exclusion classification
 * and domain hint extraction.
 */
object SmartOtpParser {
    const val DEFAULT_OTP_TTL_MS: Long = 60_000L

    private val OTP_KEYWORD_REGEX = Regex(
        """\b(otp|one[- ]?time|verification|verify|passcode|security code|login code|auth code|2fa|mfa|pin code|sign[- ]?in code|code is|code:)\b""",
        RegexOption.IGNORE_CASE
    )
    private val LABELED_CODE_REGEX = Regex(
        """(?:otp|code|passcode|pin)\s*(?:is|:|-)?\s*([0-9]{4,8})\b""",
        RegexOption.IGNORE_CASE
    )
    private val STANDALONE_CODE_REGEX = Regex("""\b([0-9]{4,8})\b""")
    private val DOMAIN_REGEX = Regex("""(?:https?://)?([a-z0-9-]+(?:\.[a-z0-9-]+)+)""", RegexOption.IGNORE_CASE)

    private val BANKING_KEYWORDS = listOf(
        "upi", "bank", "hdfc", "icici", "sbi", "axis", "kotak", "amex", "chase", "citibank",
        "wellsfargo", "bofa", "barclays", "hsbc", "paypal", "paytm", "phonepe", "gpay",
        "neft", "imps", "rtgs", "debit card", "credit card", "a/c", "acct", "transaction",
        "cvv", "netbanking", "card ending", "spent rs", "inr ", "usd $"
    )

    fun isBankingOrUpiMessage(sender: String, body: String): Boolean {
        val combined = "$sender $body".lowercase()
        return BANKING_KEYWORDS.any { combined.contains(it) }
    }

    /**
     * Extracts a 4-8 digit OTP from an SMS or notification body. Returns `null` if the message
     * is not an OTP message, or if [excludeBankingOtp] is true and the message is banking/UPI.
     */
    fun parse(
        sender: String,
        body: String,
        excludeBankingOtp: Boolean = false,
        nowMs: Long = System.currentTimeMillis(),
        ttlMs: Long = DEFAULT_OTP_TTL_MS
    ): ParsedOtpCandidate? {
        val trimmedBody = body.trim()
        if (trimmedBody.isEmpty()) return null
        if (!OTP_KEYWORD_REGEX.containsMatchIn(trimmedBody)) return null

        val isBanking = isBankingOrUpiMessage(sender, trimmedBody)
        if (excludeBankingOtp && isBanking) return null

        val code = LABELED_CODE_REGEX.find(trimmedBody)?.groupValues?.getOrNull(1)
            ?: STANDALONE_CODE_REGEX.findAll(trimmedBody)
                .map { it.groupValues[1] }
                .firstOrNull { candidate ->
                    // Avoid mistaking a 4-digit year (1990..2099) when a 6-digit code also exists
                    candidate.length >= 6 || !candidate.startsWith("20")
                }
            ?: STANDALONE_CODE_REGEX.find(trimmedBody)?.groupValues?.getOrNull(1)
            ?: return null

        val domainHint = DOMAIN_REGEX.find(trimmedBody)?.groupValues?.getOrNull(1)?.lowercase()
            ?: inferDomainFromSender(sender)

        return ParsedOtpCandidate(
            code = code,
            sender = sender.trim().ifEmpty { "SMS" },
            domainHint = domainHint,
            isBankingOrUpi = isBanking,
            receivedAtMs = nowMs,
            expiresAtMs = nowMs + ttlMs
        )
    }

    private fun inferDomainFromSender(sender: String): String? {
        val clean = sender.lowercase().replace(Regex("[^a-z0-9]"), "")
        return when {
            clean.contains("google") -> "google.com"
            clean.contains("github") -> "github.com"
            clean.contains("apple") -> "apple.com"
            clean.contains("amazon") -> "amazon.com"
            clean.contains("microsoft") -> "microsoft.com"
            clean.contains("slack") -> "slack.com"
            clean.contains("discord") -> "discord.com"
            else -> null
        }
    }
}

/**
 * `[FEAT-19]` Strict URL sanitizer for Browser Tab Handoff.
 * Accepts ONLY `http://` and `https://` URLs with a non-blank host; rejects
 * `javascript:`, `file:`, `intent:`, `data:`, `content:`, etc.
 */
object BrowserHandoffUrlGuard {
    fun sanitizeHttpUrl(rawUrl: String?): String? {
        val trimmed = rawUrl?.trim() ?: return null
        if (trimmed.isEmpty() || trimmed.length > 4096) return null
        val parsed = runCatching { URI(trimmed) }.getOrNull() ?: return null
        val scheme = parsed.scheme?.lowercase() ?: return null
        if (scheme != "http" && scheme != "https") return null
        if (parsed.host.isNullOrBlank()) return null
        return parsed.toASCIIString()
    }
}

/**
 * `[FEAT-19]` Smart OTP Auto-Fill & Browser Tab Handoff module.
 * - Parses incoming SMS OTPs in memory with 60s TTL and optional Banking/UPI exclusion toggle.
 * - Bridges detected OTPs to Mac (`OTP_CODE_BRIDGE`) and answers on-demand `OTP_AUTOFILL_REQUEST`.
 * - Hands off active browser URLs bidirectionally (`BROWSER_TAB_HANDOFF` / `BROWSER_TAB_ACK`),
 *   falling back to [OfflineQueueEngine] when disconnected so links deliver silently on reconnect.
 */
class SmartOtpAndHandoffModule(
    context: Context,
    private val router: DroidLinkTransportRouter,
    private val isConnectedProvider: () -> Boolean = { true },
    private val offlineQueueEngineProvider: () -> OfflineQueueEngine? = { null },
    private val onSensitiveOtpBridged: ((contentHash: String, ttlMs: Long) -> Unit)? = null,
    private val clockMs: () -> Long = { System.currentTimeMillis() }
) : DroidLinkFeatureModule {

    private val appContext = context.applicationContext
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val prefs = appContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
    private val otpLock = Any()
    private val recentOtps = ArrayDeque<ParsedOtpCandidate>(16)

    override val handledTypes: Set<String> = setOf(
        MessageTypes.OTP_AUTOFILL_REQUEST,
        MessageTypes.BROWSER_TAB_HANDOFF,
        MessageTypes.BROWSER_TAB_ACK
    )

    private val _excludeBankingOtp = MutableStateFlow(prefs.getBoolean(KEY_EXCLUDE_BANKING_OTP, true))
    val excludeBankingOtp: StateFlow<Boolean> = _excludeBankingOtp.asStateFlow()

    private val _otpAutoFillEnabled = MutableStateFlow(prefs.getBoolean(KEY_OTP_ENABLED, true))
    val otpAutoFillEnabled: StateFlow<Boolean> = _otpAutoFillEnabled.asStateFlow()

    private val _latestOtp = MutableStateFlow<ParsedOtpCandidate?>(null)
    val latestOtp: StateFlow<ParsedOtpCandidate?> = _latestOtp.asStateFlow()

    private val _activeObservedBrowserUrl = MutableStateFlow<String?>(null)
    val activeObservedBrowserUrl: StateFlow<String?> = _activeObservedBrowserUrl.asStateFlow()

    private val _lastHandoffTab = MutableStateFlow<BrowserTabHandoffPayload?>(null)
    val lastHandoffTab: StateFlow<BrowserTabHandoffPayload?> = _lastHandoffTab.asStateFlow()

    fun setExcludeBankingOtp(exclude: Boolean) {
        _excludeBankingOtp.value = exclude
        prefs.edit().putBoolean(KEY_EXCLUDE_BANKING_OTP, exclude).apply()
    }

    fun setOtpAutoFillEnabled(enabled: Boolean) {
        _otpAutoFillEnabled.value = enabled
        prefs.edit().putBoolean(KEY_OTP_ENABLED, enabled).apply()
    }

    /**
     * Called by `SmsReceiver` or notification listener when an SMS arrives.
     * Parses OTP in memory only (never stored on disk) and pushes to Mac when connected.
     */
    fun onIncomingSms(sender: String, body: String): ParsedOtpCandidate? {
        if (!_otpAutoFillEnabled.value) return null
        val now = clockMs()
        val parsed = SmartOtpParser.parse(
            sender = sender,
            body = body,
            excludeBankingOtp = _excludeBankingOtp.value,
            nowMs = now
        ) ?: return null

        synchronized(otpLock) {
            pruneExpiredLocked(now)
            val alreadyRecent = recentOtps.any { existing ->
                existing.code == parsed.code && (now - existing.receivedAtMs) <= 10_000L
            }
            if (alreadyRecent) return null
            recentOtps.addFirst(parsed)
            while (recentOtps.size > 12) recentOtps.removeLast()
        }
        _latestOtp.value = parsed

        val ttlMs = (parsed.expiresAtMs - now).coerceAtLeast(5_000L)
        onSensitiveOtpBridged?.invoke(OfflineQueueEngine.sha256Hex(parsed.code), ttlMs)

        if (isConnectedProvider()) {
            scope.launch {
                router.send(
                    type = MessageTypes.OTP_CODE_BRIDGE,
                    payload = OtpCodeBridgePayload(
                        otpId = parsed.otpId,
                        code = parsed.code,
                        sender = parsed.sender,
                        appName = "SMS",
                        receivedAtMs = parsed.receivedAtMs,
                        expiresAtMs = parsed.expiresAtMs
                    ),
                    serializer = OtpCodeBridgePayload.serializer()
                )
            }
        }
        return parsed
    }

    /**
     * Finds the freshest non-expired OTP matching an optional domain/app hint.
     */
    fun findMatchingActiveOtp(
        domain: String? = null,
        appName: String? = null,
        maxAgeSeconds: Int = 120
    ): ParsedOtpCandidate? {
        val now = clockMs()
        val cutoff = now - (maxAgeSeconds.coerceIn(5, 300) * 1_000L)
        val normDomain = domain?.trim()?.lowercase()?.takeIf { it.isNotEmpty() }
        val normApp = appName?.trim()?.lowercase()?.takeIf { it.isNotEmpty() }

        synchronized(otpLock) {
            pruneExpiredLocked(now)
            val eligible = recentOtps.filter { it.receivedAtMs >= cutoff && now < it.expiresAtMs }
            if (eligible.isEmpty()) return null
            if (normDomain != null) {
                eligible.firstOrNull { candidate ->
                    candidate.domainHint?.contains(normDomain) == true ||
                        normDomain.contains(candidate.domainHint ?: "\u0000") ||
                        candidate.sender.lowercase().contains(normDomain.substringBefore('.'))
                }?.let { return it }
            }
            if (normApp != null) {
                eligible.firstOrNull { candidate ->
                    candidate.sender.lowercase().contains(normApp)
                }?.let { return it }
            }
            return eligible.first()
        }
    }

    /**
     * Updated by opt-in `DroidLinkAccessibilityService` when the user is viewing a browser URL bar.
     */
    fun onActiveBrowserUrlObserved(rawUrl: String?) {
        val clean = BrowserHandoffUrlGuard.sanitizeHttpUrl(rawUrl)
        if (clean != null) {
            _activeObservedBrowserUrl.value = clean
        }
    }

    /**
     * Sends a validated `http://` or `https://` browser tab to Mac immediately when connected,
     * or enqueues it durably in [OfflineQueueEngine] when offline.
     */
    fun handoffBrowserTabToMac(
        rawUrl: String,
        title: String = "",
        browserName: String = "Chrome",
        scrollFraction: Double? = null,
        targetDeviceId: String? = null
    ): Boolean {
        val cleanUrl = BrowserHandoffUrlGuard.sanitizeHttpUrl(rawUrl) ?: return false
        val payload = BrowserTabHandoffPayload(
            url = cleanUrl,
            title = title.ifBlank { cleanUrl },
            browserName = browserName,
            scrollFraction = scrollFraction,
            sourcePlatform = "android",
            openImmediately = true
        )
        _lastHandoffTab.value = payload

        if (isConnectedProvider()) {
            scope.launch {
                router.send(
                    type = MessageTypes.BROWSER_TAB_HANDOFF,
                    payload = payload,
                    serializer = BrowserTabHandoffPayload.serializer(),
                    targetDeviceId = targetDeviceId
                )
            }
        } else {
            val queue = offlineQueueEngineProvider()
            if (queue != null) {
                scope.launch {
                    queue.enqueueLink(url = cleanUrl, title = title, targetDeviceId = targetDeviceId)
                }
            }
        }
        return true
    }

    override suspend fun handle(envelope: RawWireEnvelope) {
        when (envelope.type) {
            MessageTypes.OTP_AUTOFILL_REQUEST -> {
                val req = ProtocolCodec.decodePayload(envelope, OtpAutofillRequestPayload.serializer())
                val match = if (_otpAutoFillEnabled.value) {
                    findMatchingActiveOtp(
                        domain = req.domain,
                        appName = req.appName,
                        maxAgeSeconds = req.maxAgeSeconds
                    )
                } else null

                val response = if (match != null) {
                    OtpAutofillResultPayload(
                        requestId = req.requestId,
                        otpId = match.otpId,
                        code = match.code,
                        sender = match.sender,
                        domainHint = match.domainHint,
                        autoTyped = false,
                        expiresAtMs = match.expiresAtMs
                    )
                } else {
                    OtpAutofillResultPayload(
                        requestId = req.requestId,
                        otpId = "",
                        code = "",
                        sender = "",
                        expiresAtMs = 0L,
                        errorMessage = if (!_otpAutoFillEnabled.value) {
                            "Smart OTP Auto-Fill disabled on Android"
                        } else {
                            "No active OTP available"
                        }
                    )
                }
                router.send(
                    type = MessageTypes.OTP_AUTOFILL_RESULT,
                    payload = response,
                    serializer = OtpAutofillResultPayload.serializer(),
                    targetDeviceId = envelope.deviceId
                )
            }

            MessageTypes.BROWSER_TAB_HANDOFF -> {
                val req = ProtocolCodec.decodePayload(envelope, BrowserTabHandoffPayload.serializer())
                val cleanUrl = BrowserHandoffUrlGuard.sanitizeHttpUrl(req.url)
                if (cleanUrl == null) {
                    router.send(
                        type = MessageTypes.BROWSER_TAB_ACK,
                        payload = BrowserTabAckPayload(
                            handoffId = req.handoffId,
                            opened = false,
                            errorMessage = "Rejected unsafe non-HTTP(S) URL scheme"
                        ),
                        serializer = BrowserTabAckPayload.serializer(),
                        targetDeviceId = envelope.deviceId
                    )
                    return
                }
                _lastHandoffTab.value = req.copy(url = cleanUrl)
                val opened = if (req.openImmediately) {
                    runCatching {
                        val intent = Intent(Intent.ACTION_VIEW, Uri.parse(cleanUrl)).apply {
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        }
                        appContext.startActivity(intent)
                        true
                    }.getOrDefault(false)
                } else {
                    true
                }
                router.send(
                    type = MessageTypes.BROWSER_TAB_ACK,
                    payload = BrowserTabAckPayload(
                        handoffId = req.handoffId,
                        opened = opened,
                        targetBrowser = "Android Default Browser",
                        errorMessage = if (opened) null else "Failed to launch Android browser"
                    ),
                    serializer = BrowserTabAckPayload.serializer(),
                    targetDeviceId = envelope.deviceId
                )
            }

            MessageTypes.BROWSER_TAB_ACK -> {
                // Handled passively
            }
        }
    }

    private fun pruneExpiredLocked(nowMs: Long) {
        val iter = recentOtps.iterator()
        while (iter.hasNext()) {
            if (nowMs >= iter.next().expiresAtMs) {
                iter.remove()
            }
        }
        val cur = _latestOtp.value
        if (cur != null && nowMs >= cur.expiresAtMs) {
            _latestOtp.value = recentOtps.firstOrNull()
        }
    }

    companion object {
        private const val PREFS_NAME = "droidlink_smart_otp_v3"
        private const val KEY_EXCLUDE_BANKING_OTP = "exclude_banking_otp"
        private const val KEY_OTP_ENABLED = "otp_autofill_enabled"
    }
}
