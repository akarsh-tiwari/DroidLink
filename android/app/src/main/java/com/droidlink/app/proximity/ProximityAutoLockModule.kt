package com.droidlink.app.proximity

import android.content.Context
import com.droidlink.app.protocol.DroidLinkFeatureModule
import com.droidlink.app.protocol.DroidLinkTransportRouter
import com.droidlink.app.protocol.MessageTypes
import com.droidlink.app.protocol.ProtocolCodec
import com.droidlink.app.protocol.ProximityLockConfigPayload
import com.droidlink.app.protocol.ProximityLockStatusPayload
import com.droidlink.app.protocol.ProximityUnlockChallengePayload
import com.droidlink.app.protocol.ProximityUnlockResponsePayload
import com.droidlink.app.protocol.RawWireEnvelope
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import java.nio.charset.StandardCharsets
import java.security.MessageDigest
import javax.crypto.Mac
import javax.crypto.spec.SecretKeySpec
import kotlin.math.ceil

/**
 * 1D Scalar Kalman Filter + Sliding Moving-Average Smoother for background BLE RSSI tracking.
 * Suppresses multipath indoor noise spikes while tracking walk-away / walk-back distance transitions cleanly.
 */
class RssiKalmanFilter(
    private val processNoiseQ: Double = 0.08,
    private val measurementNoiseR: Double = 4.0,
    movingAverageWindow: Int = 5
) {
    private val windowSize = movingAverageWindow.coerceIn(1, 20)
    private val history = ArrayDeque<Double>(windowSize)
    private var initialized: Boolean = false
    private var estimateX: Double = -65.0
    private var errorCovarianceP: Double = 1.0

    @Synchronized
    fun update(rawRssiDbm: Int): Double {
        val z = rawRssiDbm.coerceIn(-110, 0).toDouble()
        if (!initialized) {
            estimateX = z
            errorCovarianceP = 1.0
            initialized = true
        } else {
            // Predict
            val predictedP = errorCovarianceP + processNoiseQ
            // Update
            val kalmanGain = predictedP / (predictedP + measurementNoiseR)
            estimateX += kalmanGain * (z - estimateX)
            errorCovarianceP = (1.0 - kalmanGain) * predictedP
        }

        if (history.size >= windowSize) {
            history.removeFirst()
        }
        history.addLast(estimateX)
        return history.average()
    }

    @Synchronized
    fun currentEstimate(): Double? = if (initialized) history.average() else null

    @Synchronized
    fun reset() {
        initialized = false
        estimateX = -65.0
        errorCovarianceP = 1.0
        history.clear()
    }
}

data class ProximityLockPolicy(
    val autoLockEnabled: Boolean = false,
    val autoUnlockEnabled: Boolean = false,
    val nearThresholdDbm: Double = -58.0,
    val farThresholdDbm: Double = -76.0,
    val awayGraceSeconds: Int = 10,
    val nearConfirmSeconds: Int = 2,
    val requireBiometricForUnlock: Boolean = true,
    val signalLossTimeoutSeconds: Int = 10,
    val unlockCooldownSeconds: Int = 15
) {
    fun validated(): ProximityLockPolicy {
        val near = nearThresholdDbm.coerceIn(-80.0, -35.0)
        val far = farThresholdDbm.coerceIn(-100.0, near - 6.0)
        return copy(
            nearThresholdDbm = near,
            farThresholdDbm = far,
            awayGraceSeconds = awayGraceSeconds.coerceIn(3, 120),
            nearConfirmSeconds = nearConfirmSeconds.coerceIn(1, 15),
            signalLossTimeoutSeconds = signalLossTimeoutSeconds.coerceIn(3, 60),
            unlockCooldownSeconds = unlockCooldownSeconds.coerceIn(5, 120)
        )
    }

    fun toPayload(): ProximityLockConfigPayload = ProximityLockConfigPayload(
        autoLockEnabled = autoLockEnabled,
        autoUnlockEnabled = autoUnlockEnabled,
        nearThresholdDbm = nearThresholdDbm,
        farThresholdDbm = farThresholdDbm,
        awayGraceSeconds = awayGraceSeconds,
        requireBiometricForUnlock = requireBiometricForUnlock
    )
}

enum class ProximityLockState(val wireName: String) {
    UNKNOWN("unknown"),
    PRESENT("present"),
    AWAY_GRACE("away_grace"),
    LOCKED_AWAY("locked_away"),
    UNLOCK_PENDING("unlock_pending");

    companion object {
        fun fromWireName(name: String): ProximityLockState =
            entries.firstOrNull { it.wireName.equals(name, ignoreCase = true) } ?: UNKNOWN
    }
}

enum class ProximityLockAction {
    NONE,
    LOCK_MAC,
    ISSUE_UNLOCK_CHALLENGE
}

data class ProximityLockTransition(
    val state: ProximityLockState,
    val action: ProximityLockAction,
    val awayCountdownSeconds: Int
)

/**
 * Deterministic state machine governing BLE Proximity Auto-Lock and Biometric-Gated Auto-Unlock.
 */
class ProximityLockStateMachine(
    initialPolicy: ProximityLockPolicy = ProximityLockPolicy()
) {
    private var policy: ProximityLockPolicy = initialPolicy.validated()
    private var state: ProximityLockState = ProximityLockState.UNKNOWN
    private var awaySinceMs: Long? = null
    private var nearSinceMs: Long? = null
    private var lastSampleMs: Long? = null
    private var lastUnlockChallengeMs: Long = 0L

    @Synchronized
    fun updatePolicy(newPolicy: ProximityLockPolicy) {
        policy = newPolicy.validated()
        if (!policy.autoLockEnabled && state == ProximityLockState.AWAY_GRACE) {
            state = ProximityLockState.PRESENT
            awaySinceMs = null
        }
    }

    @Synchronized
    fun currentPolicy(): ProximityLockPolicy = policy

    @Synchronized
    fun currentState(): ProximityLockState = state

    @Synchronized
    fun reset() {
        state = ProximityLockState.UNKNOWN
        awaySinceMs = null
        nearSinceMs = null
        lastSampleMs = null
        lastUnlockChallengeMs = 0L
    }

    @Synchronized
    fun evaluate(
        filteredRssiDbm: Double?,
        macScreenLocked: Boolean,
        nowMs: Long
    ): ProximityLockTransition {
        if (filteredRssiDbm != null) {
            lastSampleMs = nowMs
        }

        val signalLost = filteredRssiDbm == null ||
            (lastSampleMs != null && nowMs - lastSampleMs!! >= policy.signalLossTimeoutSeconds * 1_000L)

        // Case 1: Mac screen is currently locked -> evaluate Auto-Unlock if opted in
        if (macScreenLocked) {
            awaySinceMs = null
            if (state != ProximityLockState.UNLOCK_PENDING) {
                state = ProximityLockState.LOCKED_AWAY
            }
            if (policy.autoUnlockEnabled && !signalLost && filteredRssiDbm != null && filteredRssiDbm >= policy.nearThresholdDbm) {
                val start = nearSinceMs ?: nowMs.also { nearSinceMs = it }
                val sustainedMs = (nowMs - start).coerceAtLeast(0L)
                val cooldownElapsed = (nowMs - lastUnlockChallengeMs) >= policy.unlockCooldownSeconds * 1_000L
                if (sustainedMs >= policy.nearConfirmSeconds * 1_000L && cooldownElapsed) {
                    state = ProximityLockState.UNLOCK_PENDING
                    lastUnlockChallengeMs = nowMs
                    return ProximityLockTransition(state, ProximityLockAction.ISSUE_UNLOCK_CHALLENGE, 0)
                }
            } else {
                nearSinceMs = null
            }
            return ProximityLockTransition(state, ProximityLockAction.NONE, 0)
        }

        // Case 2: Mac screen is unlocked -> evaluate Auto-Lock when user walks away
        nearSinceMs = null
        if (state == ProximityLockState.LOCKED_AWAY || state == ProximityLockState.UNLOCK_PENDING) {
            state = ProximityLockState.PRESENT
            awaySinceMs = null
        }

        val isFar = signalLost || (filteredRssiDbm != null && filteredRssiDbm <= policy.farThresholdDbm)
        val isBackInRange = !signalLost && filteredRssiDbm != null && filteredRssiDbm > (policy.farThresholdDbm + 3.0)

        if (!policy.autoLockEnabled) {
            state = if (isFar) ProximityLockState.UNKNOWN else ProximityLockState.PRESENT
            awaySinceMs = null
            return ProximityLockTransition(state, ProximityLockAction.NONE, 0)
        }

        if (isFar) {
            if (state == ProximityLockState.UNKNOWN && lastSampleMs == null) {
                // Never seen near yet; do not lock before first presence
                return ProximityLockTransition(state, ProximityLockAction.NONE, 0)
            }
            val start = awaySinceMs ?: nowMs.also { awaySinceMs = it }
            val elapsedMs = (nowMs - start).coerceAtLeast(0L)
            val graceMs = policy.awayGraceSeconds * 1_000L
            if (elapsedMs >= graceMs) {
                state = ProximityLockState.LOCKED_AWAY
                awaySinceMs = null
                return ProximityLockTransition(state, ProximityLockAction.LOCK_MAC, 0)
            } else {
                state = ProximityLockState.AWAY_GRACE
                val remainingSec = ceil((graceMs - elapsedMs) / 1000.0).toInt().coerceAtLeast(1)
                return ProximityLockTransition(state, ProximityLockAction.NONE, remainingSec)
            }
        } else if (isBackInRange || state == ProximityLockState.UNKNOWN) {
            state = ProximityLockState.PRESENT
            awaySinceMs = null
            return ProximityLockTransition(state, ProximityLockAction.NONE, 0)
        }

        // Within 3 dBm hysteresis band during AWAY_GRACE: keep existing countdown running
        if (state == ProximityLockState.AWAY_GRACE && awaySinceMs != null) {
            val elapsedMs = (nowMs - awaySinceMs!!).coerceAtLeast(0L)
            val graceMs = policy.awayGraceSeconds * 1_000L
            if (elapsedMs >= graceMs) {
                state = ProximityLockState.LOCKED_AWAY
                awaySinceMs = null
                return ProximityLockTransition(state, ProximityLockAction.LOCK_MAC, 0)
            }
            val remainingSec = ceil((graceMs - elapsedMs) / 1000.0).toInt().coerceAtLeast(1)
            return ProximityLockTransition(state, ProximityLockAction.NONE, remainingSec)
        }

        return ProximityLockTransition(state, ProximityLockAction.NONE, 0)
    }
}

/**
 * Cryptographic challenge-response helper for Biometric-Gated Proximity Auto-Unlock.
 * Uses HMAC-SHA256 derived from the paired mTLS certificate fingerprints, strict expiry checks,
 * constant-time MAC verification, and a single-use consumed-challenge replay cache.
 */
object ProximityUnlockCrypto {
    private const val UNLOCK_KDF_DOMAIN = "droidlink-proximity-unlock-v2"
    private const val MAX_CHALLENGE_LIFETIME_MS = 60_000L

    fun deriveUnlockKey(fingerprintA: String, fingerprintB: String): ByteArray {
        val baseKey = DroidLinkBleSpec.deriveSharedProximityKey(fingerprintA, fingerprintB)
        val mac = Mac.getInstance("HmacSHA256")
        mac.init(SecretKeySpec(baseKey, "HmacSHA256"))
        return mac.doFinal(UNLOCK_KDF_DOMAIN.toByteArray(StandardCharsets.UTF_8))
    }

    fun signChallenge(
        challenge: ProximityUnlockChallengePayload,
        biometricVerified: Boolean,
        localFingerprint: String,
        peerFingerprint: String
    ): String {
        val key = deriveUnlockKey(localFingerprint, peerFingerprint)
        val canonical = canonicalString(challenge, biometricVerified)
        val mac = Mac.getInstance("HmacSHA256")
        mac.init(SecretKeySpec(key, "HmacSHA256"))
        return mac.doFinal(canonical.toByteArray(StandardCharsets.UTF_8))
            .joinToString("") { "%02x".format(it) }
    }

    fun verifyResponse(
        challenge: ProximityUnlockChallengePayload,
        response: ProximityUnlockResponsePayload,
        localFingerprint: String,
        peerFingerprint: String,
        consumedChallengeIds: MutableSet<String>,
        nowMs: Long = System.currentTimeMillis()
    ): Boolean {
        if (!response.approved) return false
        if (response.challengeId != challenge.challengeId) return false
        if (challenge.requireBiometric && !response.biometricVerified) return false
        if (challenge.expiresAtMs <= challenge.issuedAtMs) return false
        if (challenge.expiresAtMs - challenge.issuedAtMs > MAX_CHALLENGE_LIFETIME_MS) return false
        if (nowMs > challenge.expiresAtMs || nowMs + 5_000L < challenge.issuedAtMs) return false
        if (challenge.challengeId in consumedChallengeIds) return false

        val expectedHex = signChallenge(
            challenge = challenge,
            biometricVerified = response.biometricVerified,
            localFingerprint = localFingerprint,
            peerFingerprint = peerFingerprint
        )
        val expectedBytes = expectedHex.lowercase().toByteArray(StandardCharsets.US_ASCII)
        val actualBytes = response.hmacSignatureHex.trim().lowercase().toByteArray(StandardCharsets.US_ASCII)
        if (!MessageDigest.isEqual(expectedBytes, actualBytes)) {
            return false
        }
        consumedChallengeIds.add(challenge.challengeId)
        return true
    }

    private fun canonicalString(
        challenge: ProximityUnlockChallengePayload,
        biometricVerified: Boolean
    ): String =
        "${challenge.challengeId}|${challenge.nonceHex.lowercase()}|${challenge.macDeviceId}|${challenge.issuedAtMs}|${challenge.expiresAtMs}|$biometricVerified"
}

data class ProximityAutoLockUiState(
    val policy: ProximityLockPolicy = ProximityLockPolicy(),
    val lockState: ProximityLockState = ProximityLockState.UNKNOWN,
    val rawRssiDbm: Int? = null,
    val filteredRssiDbm: Double? = null,
    val awayCountdownSeconds: Int = 0,
    val macScreenLocked: Boolean = false,
    val keychainUnlockConfigured: Boolean = false,
    val pendingChallenge: ProximityUnlockChallengePayload? = null,
    val lastStatusNote: String? = null
)

/**
 * Android companion module for BLE Proximity Auto-Lock & Biometric-Gated Auto-Unlock (#15).
 */
class ProximityAutoLockModule(
    context: Context,
    private val router: DroidLinkTransportRouter,
    private val localFingerprintProvider: () -> String,
    private val activePeerFingerprintProvider: () -> String?
) : DroidLinkFeatureModule {

    private val prefs = context.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val kalmanFilter = RssiKalmanFilter()

    override val handledTypes: Set<String> = setOf(
        MessageTypes.PROXIMITY_LOCK_CONFIG,
        MessageTypes.PROXIMITY_LOCK_STATUS,
        MessageTypes.PROXIMITY_UNLOCK_CHALLENGE
    )

    private val _uiState = MutableStateFlow(ProximityAutoLockUiState(policy = loadSavedPolicy()))
    val uiState: StateFlow<ProximityAutoLockUiState> = _uiState.asStateFlow()

    fun onLocalBleRssiSample(rssiDbm: Int) {
        val smoothed = kalmanFilter.update(rssiDbm)
        _uiState.update {
            it.copy(rawRssiDbm = rssiDbm, filteredRssiDbm = smoothed)
        }
    }

    fun updatePolicy(transform: (ProximityLockPolicy) -> ProximityLockPolicy) {
        val next = transform(_uiState.value.policy).validated()
        savePolicy(next)
        _uiState.update { it.copy(policy = next) }
        syncPolicyToMac(next)
    }

    fun syncPolicyToMac(policy: ProximityLockPolicy = _uiState.value.policy) {
        scope.launch {
            runCatching {
                router.send(
                    type = MessageTypes.PROXIMITY_LOCK_CONFIG,
                    payload = policy.toPayload(),
                    serializer = ProximityLockConfigPayload.serializer()
                )
            }
        }
    }

    /**
     * Approves the pending Mac proximity unlock challenge after Android BiometricPrompt succeeds
     * (or mTLS proximity verification if biometric requirement was disabled by the user).
     */
    fun approvePendingChallenge(biometricVerified: Boolean) {
        val challenge = _uiState.value.pendingChallenge ?: return
        if (challenge.requireBiometric && !biometricVerified) {
            denyPendingChallenge("Biometric authentication required")
            return
        }
        val peerFp = activePeerFingerprintProvider()
        if (peerFp.isNullOrBlank()) {
            denyPendingChallenge("Paired Mac fingerprint unavailable")
            return
        }
        val sig = ProximityUnlockCrypto.signChallenge(
            challenge = challenge,
            biometricVerified = biometricVerified,
            localFingerprint = localFingerprintProvider(),
            peerFingerprint = peerFp
        )
        _uiState.update {
            it.copy(
                pendingChallenge = null,
                lastStatusNote = "Sent biometric-verified unlock token to ${challenge.macName}"
            )
        }
        scope.launch {
            runCatching {
                router.send(
                    type = MessageTypes.PROXIMITY_UNLOCK_RESPONSE,
                    payload = ProximityUnlockResponsePayload(
                        challengeId = challenge.challengeId,
                        approved = true,
                        biometricVerified = biometricVerified,
                        hmacSignatureHex = sig,
                        respondedAtMs = System.currentTimeMillis()
                    ),
                    serializer = ProximityUnlockResponsePayload.serializer(),
                    targetDeviceId = challenge.macDeviceId
                )
            }
        }
    }

    fun denyPendingChallenge(reason: String = "Denied on Android") {
        val challenge = _uiState.value.pendingChallenge ?: return
        _uiState.update {
            it.copy(
                pendingChallenge = null,
                lastStatusNote = reason
            )
        }
        scope.launch {
            runCatching {
                router.send(
                    type = MessageTypes.PROXIMITY_UNLOCK_RESPONSE,
                    payload = ProximityUnlockResponsePayload(
                        challengeId = challenge.challengeId,
                        approved = false,
                        biometricVerified = false,
                        hmacSignatureHex = "",
                        respondedAtMs = System.currentTimeMillis(),
                        reason = reason
                    ),
                    serializer = ProximityUnlockResponsePayload.serializer(),
                    targetDeviceId = challenge.macDeviceId
                )
            }
        }
    }

    override suspend fun handle(envelope: RawWireEnvelope) {
        when (envelope.type) {
            MessageTypes.PROXIMITY_LOCK_CONFIG -> {
                val cfg = ProtocolCodec.decodePayload(envelope, ProximityLockConfigPayload.serializer())
                val merged = _uiState.value.policy.copy(
                    autoLockEnabled = cfg.autoLockEnabled,
                    autoUnlockEnabled = cfg.autoUnlockEnabled,
                    nearThresholdDbm = cfg.nearThresholdDbm,
                    farThresholdDbm = cfg.farThresholdDbm,
                    awayGraceSeconds = cfg.awayGraceSeconds,
                    requireBiometricForUnlock = cfg.requireBiometricForUnlock
                ).validated()
                savePolicy(merged)
                _uiState.update { it.copy(policy = merged) }
            }

            MessageTypes.PROXIMITY_LOCK_STATUS -> {
                val status = ProtocolCodec.decodePayload(envelope, ProximityLockStatusPayload.serializer())
                _uiState.update {
                    it.copy(
                        lockState = ProximityLockState.fromWireName(status.state),
                        rawRssiDbm = status.rawRssiDbm ?: it.rawRssiDbm,
                        filteredRssiDbm = status.filteredRssiDbm ?: it.filteredRssiDbm,
                        awayCountdownSeconds = status.awayCountdownSeconds,
                        macScreenLocked = status.macScreenLocked,
                        keychainUnlockConfigured = status.keychainUnlockConfigured
                    )
                }
            }

            MessageTypes.PROXIMITY_UNLOCK_CHALLENGE -> {
                val challenge = ProtocolCodec.decodePayload(envelope, ProximityUnlockChallengePayload.serializer())
                val now = System.currentTimeMillis()
                if (now > challenge.expiresAtMs) return
                _uiState.update {
                    it.copy(
                        pendingChallenge = challenge,
                        lastStatusNote = "${challenge.macName} requested proximity unlock verification"
                    )
                }
                if (!challenge.requireBiometric && !_uiState.value.policy.requireBiometricForUnlock) {
                    // User explicitly disabled biometric gate -> verified mTLS proximity token auto-approves
                    approvePendingChallenge(biometricVerified = false)
                }
            }
        }
    }

    private fun loadSavedPolicy(): ProximityLockPolicy = ProximityLockPolicy(
        autoLockEnabled = prefs.getBoolean("auto_lock_enabled", false),
        autoUnlockEnabled = prefs.getBoolean("auto_unlock_enabled", false),
        nearThresholdDbm = prefs.getFloat("near_threshold_dbm", -58f).toDouble(),
        farThresholdDbm = prefs.getFloat("far_threshold_dbm", -76f).toDouble(),
        awayGraceSeconds = prefs.getInt("away_grace_seconds", 10),
        requireBiometricForUnlock = prefs.getBoolean("require_biometric_unlock", true)
    ).validated()

    private fun savePolicy(policy: ProximityLockPolicy) {
        prefs.edit()
            .putBoolean("auto_lock_enabled", policy.autoLockEnabled)
            .putBoolean("auto_unlock_enabled", policy.autoUnlockEnabled)
            .putFloat("near_threshold_dbm", policy.nearThresholdDbm.toFloat())
            .putFloat("far_threshold_dbm", policy.farThresholdDbm.toFloat())
            .putInt("away_grace_seconds", policy.awayGraceSeconds)
            .putBoolean("require_biometric_unlock", policy.requireBiometricForUnlock)
            .apply()
    }

    companion object {
        private const val PREFS_NAME = "droidlink_proximity_autolock"
    }
}
