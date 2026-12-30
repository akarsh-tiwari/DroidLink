package com.droidlink.app.security

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.hardware.biometrics.BiometricManager
import android.hardware.biometrics.BiometricPrompt
import android.os.CancellationSignal
import androidx.core.content.ContextCompat
import com.droidlink.app.productivity.db.SecurityAuditLogDao
import com.droidlink.app.productivity.db.SecurityAuditLogEntity
import com.droidlink.app.protocol.DroidLinkFeatureModule
import com.droidlink.app.protocol.DroidLinkTransportRouter
import com.droidlink.app.protocol.MessageTypes
import com.droidlink.app.protocol.PairRevokePayload
import com.droidlink.app.protocol.PrivacyBlackoutSetPayload
import com.droidlink.app.protocol.PrivacyBlackoutStatusPayload
import com.droidlink.app.protocol.ProtocolCodec
import com.droidlink.app.protocol.RawWireEnvelope
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import java.net.Inet4Address
import java.net.InetAddress
import java.nio.charset.StandardCharsets
import java.security.MessageDigest
import java.util.concurrent.ConcurrentHashMap

/**
 * `[FEAT-18]` Pure hash-chain verifier and generator for the tamper-evident Security Audit Log.
 */
object AuditChainVerifier {
    const val GENESIS_HASH: String = "0000000000000000000000000000000000000000000000000000000000000000"

    fun computeEntryHash(
        prevHash: String,
        sequenceNumber: Long,
        timestampMs: Long,
        eventType: String,
        actor: String,
        details: String
    ): String {
        val canonical = "$prevHash|$sequenceNumber|$timestampMs|$eventType|$actor|$details"
        val digest = MessageDigest.getInstance("SHA-256")
            .digest(canonical.toByteArray(StandardCharsets.UTF_8))
        return digest.joinToString("") { "%02x".format(it) }
    }

    /**
     * Verifies unbroken sequence monotonicity, previous-hash linkage, and SHA-256 digest
     * authenticity across the entire ordered audit chain.
     */
    fun verifyChain(entries: List<SecurityAuditLogEntity>): Boolean {
        var expectedPrev = GENESIS_HASH
        var expectedSeq = 1L
        for (entry in entries) {
            if (entry.sequenceNumber != expectedSeq) return false
            if (!constantTimeEquals(entry.prevHash, expectedPrev)) return false
            val recomputed = computeEntryHash(
                prevHash = entry.prevHash,
                sequenceNumber = entry.sequenceNumber,
                timestampMs = entry.timestampMs,
                eventType = entry.eventType,
                actor = entry.actor,
                details = entry.details
            )
            if (!constantTimeEquals(entry.entryHash, recomputed)) return false
            expectedPrev = entry.entryHash
            expectedSeq++
        }
        return true
    }

    private fun constantTimeEquals(a: String, b: String): Boolean {
        val aBytes = a.toByteArray(StandardCharsets.UTF_8)
        val bBytes = b.toByteArray(StandardCharsets.UTF_8)
        return MessageDigest.isEqual(aBytes, bBytes)
    }
}

/**
 * `[FEAT-18]` Pure LAN-Only Strict Mode host validator.
 * Allows exclusively RFC 1918 private LAN (`10/8`, `172.16/12`, `192.168/16`),
 * link-local (`169.254/16`), CGNAT/hotspot private ranges (`100.64/10` blocked in strict LAN),
 * and USB loopback (`127.0.0.1`). Blocks public internet IPs, STUN/P2P relays, and hostnames.
 */
object LanStrictModeGuard {
    fun isHostAllowedInStrictLan(host: String): Boolean {
        val trimmed = host.trim().lowercase()
        if (trimmed.isEmpty()) return false
        if (trimmed == "127.0.0.1" || trimmed == "localhost") return true
        val parts = trimmed.split('.')
        if (parts.size != 4) return false
        val octets = parts.map { it.toIntOrNull() ?: return false }
        if (octets.any { it !in 0..255 }) return false
        val (a, b, _, _) = octets
        return when {
            a == 10 -> true
            a == 172 && b in 16..31 -> true
            a == 192 && b == 168 -> true
            a == 169 && b == 254 -> true
            else -> false
        }
    }

    fun isAddressAllowedInStrictLan(address: InetAddress?): Boolean {
        val v4 = address as? Inet4Address ?: return false
        return isHostAllowedInStrictLan(v4.hostAddress.orEmpty())
    }
}

/**
 * `[FEAT-18]` Pure policy gate for optional BiometricPrompt protection on remote Mac file access.
 */
class RemoteFileBiometricGate(
    private val requireBiometricProvider: () -> Boolean,
    private val approvalTtlMs: Long = 300_000L
) {
    private val approvedPeers = ConcurrentHashMap<String, Long>()

    fun isAccessAuthorized(peerDeviceId: String, nowMs: Long = System.currentTimeMillis()): Boolean {
        if (!requireBiometricProvider()) return true
        val expiresAt = approvedPeers[peerDeviceId] ?: return false
        if (nowMs <= expiresAt) return true
        approvedPeers.remove(peerDeviceId)
        return false
    }

    fun grantBiometricApproval(peerDeviceId: String, nowMs: Long = System.currentTimeMillis()) {
        approvedPeers[peerDeviceId] = nowMs + approvalTtlMs
    }

    fun revokeApproval(peerDeviceId: String) {
        approvedPeers.remove(peerDeviceId)
    }

    fun revokeAll() {
        approvedPeers.clear()
    }
}

data class PrivacyShieldState(
    val shieldEnabled: Boolean = true,
    val foregroundPackage: String? = null,
    val isSensitiveAppFocused: Boolean = false,
    val isMirrorBlackoutActive: Boolean = false,
    val blackoutReason: String? = null,
    val lanOnlyStrictMode: Boolean = false,
    val requireBiometricForRemoteFiles: Boolean = false,
    val autoExpireSensitiveSeconds: Int = 60,
    val excludedPackages: Set<String> = emptySet()
)

/**
 * `[FEAT-18]` Privacy Shield, Sensitive App Exclusion, 60s Sensitive Clipboard Auto-Expire,
 * LAN-Only Strict Mode, Biometric Remote File Gate, Remote Session Revocation, and
 * Tamper-Evident Security Audit Log.
 */
class PrivacyShieldEngine(
    context: Context,
    private val router: DroidLinkTransportRouter,
    private val auditLogDao: SecurityAuditLogDao? = null,
    private val onRevokeTrustStores: (deviceId: String) -> Unit = {},
    private val onTerminateActiveSession: (deviceId: String, reason: String) -> Unit = { _, _ -> }
) : DroidLinkFeatureModule {

    private val appContext = context.applicationContext
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val prefs = appContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
    private val auditMutex = Mutex()

    override val handledTypes: Set<String> = setOf(
        MessageTypes.PRIVACY_BLACKOUT_SET,
        MessageTypes.PRIVACY_BLACKOUT_STATUS,
        MessageTypes.PAIR_REVOKE
    )

    private val initialExcluded: Set<String> = run {
        val custom = prefs.getStringSet(KEY_CUSTOM_EXCLUDED, emptySet()).orEmpty()
        DEFAULT_SENSITIVE_PACKAGES + custom
    }

    private val _state = MutableStateFlow(
        PrivacyShieldState(
            shieldEnabled = prefs.getBoolean(KEY_SHIELD_ENABLED, true),
            lanOnlyStrictMode = prefs.getBoolean(KEY_LAN_ONLY_STRICT, false),
            requireBiometricForRemoteFiles = prefs.getBoolean(KEY_REQUIRE_BIOMETRIC, false),
            autoExpireSensitiveSeconds = prefs.getInt(KEY_AUTO_EXPIRE_SEC, DEFAULT_AUTO_EXPIRE_SECONDS),
            excludedPackages = initialExcluded
        )
    )
    val state: StateFlow<PrivacyShieldState> = _state.asStateFlow()

    val remoteFileBiometricGate = RemoteFileBiometricGate(
        requireBiometricProvider = { _state.value.requireBiometricForRemoteFiles }
    )

    private var clipboardExpireJob: Job? = null
    @Volatile
    private var lastExpiringClipboardHash: String? = null

    fun observeAuditLog(limit: Int = 200): Flow<List<SecurityAuditLogEntity>>? =
        auditLogDao?.observeRecent(limit)

    /**
     * Checks whether a given package is classified as a password manager, banking/UPI app,
     * or user-excluded sensitive app.
     */
    fun isSensitivePackage(packageName: String?): Boolean {
        val pkg = packageName?.trim()?.lowercase() ?: return false
        if (pkg.isEmpty()) return false
        if (pkg in _state.value.excludedPackages) return true
        return SENSITIVE_PACKAGE_KEYWORDS.any { keyword -> pkg.contains(keyword) }
    }

    /**
     * Returns true when clipboard sync must currently be blocked due to Privacy Shield
     * (either an excluded sensitive app is in foreground, or the text/flag is sensitive).
     */
    fun shouldBlockClipboardSync(
        foregroundPackage: String? = _state.value.foregroundPackage,
        isFlaggedSensitive: Boolean = false
    ): Boolean {
        if (!_state.value.shieldEnabled) return isFlaggedSensitive
        if (isFlaggedSensitive) return true
        return isSensitivePackage(foregroundPackage)
    }

    /**
     * Called by `DroidLinkAccessibilityService` or foreground observer whenever the top window changes.
     * Blocks clipboard sync and signals Mirror Privacy Blackout automatically when entering
     * password managers or banking/UPI apps, and restores blackout cleanly upon leaving.
     */
    fun onForegroundPackageChanged(packageName: String?) {
        val normalized = packageName?.trim()?.takeIf { it.isNotEmpty() }
        val sensitive = _state.value.shieldEnabled && isSensitivePackage(normalized)
        val previous = _state.value
        val reason = if (sensitive) "Sensitive app focused ($normalized)" else null

        _state.value = previous.copy(
            foregroundPackage = normalized,
            isSensitiveAppFocused = sensitive,
            isMirrorBlackoutActive = sensitive,
            blackoutReason = reason
        )

        if (previous.isMirrorBlackoutActive != sensitive) {
            scope.launch {
                router.send(
                    type = MessageTypes.PRIVACY_BLACKOUT_STATUS,
                    payload = PrivacyBlackoutStatusPayload(
                        active = sensitive,
                        previousBrightnessPercent = null,
                        supported = true,
                        message = reason
                    ),
                    serializer = PrivacyBlackoutStatusPayload.serializer()
                )
            }
            recordAuditEvent(
                eventType = if (sensitive) "PRIVACY_BLACKOUT_ON" else "PRIVACY_BLACKOUT_OFF",
                actor = "android_privacy_shield",
                details = if (sensitive) "Blocked clipboard & blacked out mirror for $normalized" else "Restored normal sync"
            )
        }
    }

    /**
     * `[FEAT-18]` Schedules a 60-second auto-expire timer for an OTP or sensitive clipboard entry.
     * When the timer fires, clears the Android clipboard ONLY if it still contains the same item,
     * and invokes [onExpired] so in-memory/UI history removes the sensitive entry.
     */
    fun scheduleSensitiveClipboardAutoExpire(
        contentHash: String,
        ttlMs: Long = _state.value.autoExpireSensitiveSeconds * 1_000L,
        onExpired: () -> Unit = {}
    ) {
        val effectiveTtlMs = ttlMs.coerceIn(5_000L, 300_000L)
        lastExpiringClipboardHash = contentHash
        clipboardExpireJob?.cancel()
        clipboardExpireJob = scope.launch {
            delay(effectiveTtlMs)
            if (lastExpiringClipboardHash == contentHash) {
                clearSystemClipboardIfMatching(contentHash)
                lastExpiringClipboardHash = null
                onExpired()
                recordAuditEvent(
                    eventType = "SENSITIVE_CLIPBOARD_EXPIRED",
                    actor = "android_privacy_shield",
                    details = "Auto-expired sensitive/OTP clipboard item after ${effectiveTtlMs / 1000L}s"
                )
            }
        }
    }

    fun cancelSensitiveClipboardAutoExpire() {
        clipboardExpireJob?.cancel()
        clipboardExpireJob = null
        lastExpiringClipboardHash = null
    }

    private fun clearSystemClipboardIfMatching(expectedHash: String) {
        runCatching {
            val cm = appContext.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager ?: return
            val currentText = cm.primaryClip?.getItemAt(0)?.coerceToText(appContext)?.toString()
            if (currentText != null && sha256Hex(currentText) == expectedHash) {
                cm.clearPrimaryClip()
            }
        }
    }

    fun setShieldEnabled(enabled: Boolean) {
        _state.value = _state.value.copy(shieldEnabled = enabled)
        prefs.edit().putBoolean(KEY_SHIELD_ENABLED, enabled).apply()
        recordAuditEvent("PRIVACY_SHIELD_TOGGLED", "user", "enabled=$enabled")
    }

    fun setLanOnlyStrictMode(enabled: Boolean) {
        _state.value = _state.value.copy(lanOnlyStrictMode = enabled)
        prefs.edit().putBoolean(KEY_LAN_ONLY_STRICT, enabled).apply()
        recordAuditEvent("LAN_ONLY_STRICT_MODE", "user", "enabled=$enabled")
    }

    fun setRequireBiometricForRemoteFiles(enabled: Boolean) {
        _state.value = _state.value.copy(requireBiometricForRemoteFiles = enabled)
        prefs.edit().putBoolean(KEY_REQUIRE_BIOMETRIC, enabled).apply()
        if (!enabled) remoteFileBiometricGate.revokeAll()
        recordAuditEvent("BIOMETRIC_FILE_GATE", "user", "enabled=$enabled")
    }

    fun addExcludedPackage(packageName: String) {
        val pkg = packageName.trim().lowercase()
        if (pkg.isEmpty()) return
        val next = _state.value.excludedPackages + pkg
        _state.value = _state.value.copy(excludedPackages = next)
        val custom = (prefs.getStringSet(KEY_CUSTOM_EXCLUDED, emptySet()).orEmpty() + pkg).toSet()
        prefs.edit().putStringSet(KEY_CUSTOM_EXCLUDED, custom).apply()
        recordAuditEvent("EXCLUDED_APP_ADDED", "user", "package=$pkg")
    }

    fun removeExcludedPackage(packageName: String) {
        val pkg = packageName.trim().lowercase()
        val next = _state.value.excludedPackages - pkg
        _state.value = _state.value.copy(excludedPackages = next)
        val custom = (prefs.getStringSet(KEY_CUSTOM_EXCLUDED, emptySet()).orEmpty() - pkg).toSet()
        prefs.edit().putStringSet(KEY_CUSTOM_EXCLUDED, custom).apply()
        recordAuditEvent("EXCLUDED_APP_REMOVED", "user", "package=$pkg")
    }

    fun isHostPermitted(host: String): Boolean {
        if (!_state.value.lanOnlyStrictMode) return true
        return LanStrictModeGuard.isHostAllowedInStrictLan(host)
    }

    /**
     * Prompts the Android platform [BiometricPrompt] (API 31+) to unlock remote Mac file access
     * for [peerDeviceId]. Uses framework `android.hardware.biometrics.BiometricPrompt` directly.
     */
    fun promptBiometricForRemoteFileAccess(
        peerDeviceId: String,
        peerName: String,
        onResult: (granted: Boolean, message: String) -> Unit
    ) {
        if (!_state.value.requireBiometricForRemoteFiles) {
            onResult(true, "Biometric gate disabled")
            return
        }
        val bm = appContext.getSystemService(BiometricManager::class.java)
        val canAuth = bm?.canAuthenticate(
            BiometricManager.Authenticators.BIOMETRIC_STRONG or BiometricManager.Authenticators.DEVICE_CREDENTIAL
        )
        if (canAuth != BiometricManager.BIOMETRIC_SUCCESS) {
            onResult(false, "Biometric or device credential unavailable on this device")
            return
        }
        val executor = ContextCompat.getMainExecutor(appContext)
        val prompt = BiometricPrompt.Builder(appContext)
            .setTitle("Approve Remote File Access")
            .setSubtitle("Allow $peerName to access files on this device")
            .setAllowedAuthenticators(
                BiometricManager.Authenticators.BIOMETRIC_STRONG or BiometricManager.Authenticators.DEVICE_CREDENTIAL
            )
            .build()

        prompt.authenticate(
            CancellationSignal(),
            executor,
            object : BiometricPrompt.AuthenticationCallback() {
                override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult?) {
                    remoteFileBiometricGate.grantBiometricApproval(peerDeviceId)
                    recordAuditEvent("REMOTE_FILE_BIOMETRIC_APPROVED", "user", "peer=$peerDeviceId")
                    onResult(true, "Approved")
                }

                override fun onAuthenticationError(errorCode: Int, errString: CharSequence?) {
                    recordAuditEvent("REMOTE_FILE_BIOMETRIC_DENIED", "user", "peer=$peerDeviceId err=$errString")
                    onResult(false, errString?.toString() ?: "Authentication canceled")
                }
            }
        )
    }

    /**
     * `[FEAT-18]` Remote Session Revocation: notifies peer via `PAIR_REVOKE`, wipes trust stores,
     * terminates active transport session, and records an immutable audit log entry.
     */
    fun revokeRemoteSession(
        deviceId: String,
        reason: String = "Revoked by user",
        notifyPeer: Boolean = true
    ) {
        remoteFileBiometricGate.revokeApproval(deviceId)
        scope.launch {
            if (notifyPeer) {
                runCatching {
                    router.send(
                        type = MessageTypes.PAIR_REVOKE,
                        payload = PairRevokePayload(reason = reason),
                        serializer = PairRevokePayload.serializer(),
                        targetDeviceId = deviceId
                    )
                }
            }
            onRevokeTrustStores(deviceId)
            onTerminateActiveSession(deviceId, reason)
            recordAuditEvent("REMOTE_SESSION_REVOKED", "user", "deviceId=$deviceId reason=$reason")
        }
    }

    /**
     * Appends a tamper-evident hash-chained entry to the local Room [SecurityAuditLogDao].
     */
    fun recordAuditEvent(eventType: String, actor: String, details: String) {
        val dao = auditLogDao ?: return
        scope.launch {
            appendAuditEntrySync(dao, eventType, actor, details)
        }
    }

    suspend fun appendAuditEntrySync(
        dao: SecurityAuditLogDao,
        eventType: String,
        actor: String,
        details: String,
        timestampMs: Long = System.currentTimeMillis()
    ): SecurityAuditLogEntity = auditMutex.withLock {
        val latest = dao.getLatest()
        val prevHash = latest?.entryHash ?: AuditChainVerifier.GENESIS_HASH
        val seq = (latest?.sequenceNumber ?: 0L) + 1L
        val sanitizedDetails = details.take(512)
        val entryHash = AuditChainVerifier.computeEntryHash(
            prevHash = prevHash,
            sequenceNumber = seq,
            timestampMs = timestampMs,
            eventType = eventType,
            actor = actor,
            details = sanitizedDetails
        )
        val entity = SecurityAuditLogEntity(
            sequenceNumber = seq,
            timestampMs = timestampMs,
            eventType = eventType,
            actor = actor,
            details = sanitizedDetails,
            prevHash = prevHash,
            entryHash = entryHash
        )
        dao.insert(entity)
        entity
    }

    suspend fun verifyAuditLogIntegrity(): Boolean {
        val dao = auditLogDao ?: return true
        return AuditChainVerifier.verifyChain(dao.getAllOrdered())
    }

    override suspend fun handle(envelope: RawWireEnvelope) {
        when (envelope.type) {
            MessageTypes.PRIVACY_BLACKOUT_SET -> {
                val req = ProtocolCodec.decodePayload(envelope, PrivacyBlackoutSetPayload.serializer())
                _state.value = _state.value.copy(
                    isMirrorBlackoutActive = req.enabled,
                    blackoutReason = req.reason ?: if (req.enabled) "Requested by Mac" else null
                )
                router.send(
                    type = MessageTypes.PRIVACY_BLACKOUT_STATUS,
                    payload = PrivacyBlackoutStatusPayload(
                        active = req.enabled,
                        previousBrightnessPercent = null,
                        supported = true,
                        message = req.reason
                    ),
                    serializer = PrivacyBlackoutStatusPayload.serializer(),
                    targetDeviceId = envelope.deviceId
                )
                recordAuditEvent(
                    eventType = if (req.enabled) "REMOTE_BLACKOUT_ENABLED" else "REMOTE_BLACKOUT_CLEARED",
                    actor = envelope.deviceId,
                    details = req.reason ?: "Mac toggled mirror blackout"
                )
            }

            MessageTypes.PAIR_REVOKE -> {
                val payload = ProtocolCodec.decodePayload(envelope, PairRevokePayload.serializer())
                remoteFileBiometricGate.revokeApproval(envelope.deviceId)
                onRevokeTrustStores(envelope.deviceId)
                onTerminateActiveSession(envelope.deviceId, payload.reason)
                recordAuditEvent(
                    eventType = "PEER_REVOKED_TRUST",
                    actor = envelope.deviceId,
                    details = payload.reason
                )
            }
        }
    }

    companion object {
        private const val PREFS_NAME = "droidlink_privacy_shield_v3"
        private const val KEY_SHIELD_ENABLED = "shield_enabled"
        private const val KEY_LAN_ONLY_STRICT = "lan_only_strict"
        private const val KEY_REQUIRE_BIOMETRIC = "require_biometric_files"
        private const val KEY_AUTO_EXPIRE_SEC = "auto_expire_sec"
        private const val KEY_CUSTOM_EXCLUDED = "custom_excluded_packages"

        const val DEFAULT_AUTO_EXPIRE_SECONDS: Int = 60

        val DEFAULT_SENSITIVE_PACKAGES: Set<String> = setOf(
            // Password managers & authenticators
            "com.agilebits.onepassword",
            "com.onepassword.android",
            "com.x8bit.bitwarden",
            "com.kunzisoft.keepass.free",
            "com.kunzisoft.keepass.pro",
            "keepass2android.keepass2android",
            "com.lastpass.lpandroid",
            "com.dashlane",
            "proton.android.pass",
            "io.enpass.app",
            "com.callpod.android_apps.keeper",
            "com.nordpass.android.app.password.manager",
            "com.google.android.apps.authenticator2",
            "com.azure.authenticator",
            "com.authy.authy",
            // UPI & Banking apps
            "com.google.android.apps.nbu.paisa.user", // Google Pay (UPI)
            "com.phonepe.app",
            "net.one97.paytm",
            "in.org.npci.upiapp", // BHIM UPI
            "com.dreamplug.androidapp", // CRED
            "com.sbi.lotusintouch", // SBI YONO
            "com.snapwork.hdfc", // HDFC Bank
            "com.csam.icici.bank.imobile", // ICICI iMobile
            "com.axis.mobile",
            "com.msf.kbank.mobile", // Kotak
            "com.chase.sig.android",
            "com.infonow.bofa",
            "com.citi.citimobile",
            "com.wf.wellsfargomobile",
            "com.paypal.android.p2pmobile",
            "com.venmo",
            "com.revolut.revolut"
        )

        private val SENSITIVE_PACKAGE_KEYWORDS: List<String> = listOf(
            "password", "keepass", "bitwarden", "1password", "authenticator",
            "upiapp", "mobilebank", "netbank"
        )

        fun sha256Hex(text: String): String {
            val digest = MessageDigest.getInstance("SHA-256")
                .digest(text.toByteArray(StandardCharsets.UTF_8))
            return digest.joinToString("") { "%02x".format(it) }
        }
    }
}
