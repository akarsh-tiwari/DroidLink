// Built with DroidLink by Vaibhav Tripathi.
package com.droidlink.app.security

import android.content.Context
import android.content.Intent
import com.droidlink.app.protocol.BioAuthChallengePayload
import com.droidlink.app.protocol.BioAuthResponsePayload
import com.droidlink.app.protocol.DroidLinkFeatureModule
import com.droidlink.app.protocol.DroidLinkTransportRouter
import com.droidlink.app.protocol.MessageTypes
import com.droidlink.app.protocol.ProtocolCodec
import com.droidlink.app.protocol.RawWireEnvelope
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import java.nio.charset.StandardCharsets
import java.security.PrivateKey
import java.security.PublicKey
import java.security.Signature
import java.util.Base64

/**
 * `[FEAT-8]` Pure JVM/Android canonical signing & verification engine for remote Mac `sudo` / SSH approvals.
 * Matches macOS `BiometricAuthCrypto` byte-for-byte.
 */
object RemoteAuthCanonicalSigner {
    const val CANONICAL_PREFIX = "droidlink-bio-auth-v3"
    const val CHALLENGE_LIFETIME_MS = 30_000L
    const val MAX_ALLOWED_LIFETIME_MS = 35_000L

    private val ALLOWED_KINDS = setOf("sudo", "ssh")

    fun encodeBase64Url(bytes: ByteArray): String =
        Base64.getUrlEncoder().withoutPadding().encodeToString(bytes)

    fun decodeBase64Url(value: String): ByteArray? = runCatching {
        val trimmed = value.trim()
        if (trimmed.isEmpty()) return null
        Base64.getUrlDecoder().decode(trimmed)
    }.getOrNull()

    fun sanitizeField(raw: String, maxLength: Int = 240): String {
        val sb = StringBuilder(minOf(raw.length, maxLength))
        for (ch in raw) {
            if (ch.code >= 0x20 && ch.code != 0x7F && ch != '|') {
                sb.append(ch)
                if (sb.length >= maxLength) break
            }
        }
        return sb.toString().trim()
    }

    fun isAllowedKind(kind: String): Boolean = kind.trim().lowercase() in ALLOWED_KINDS

    /**
     * Exact canonical UTF-8 payload signed by Android's ECDSA P-256 identity key.
     */
    fun canonicalPayloadBytes(challenge: BioAuthChallengePayload): ByteArray {
        val canonical = listOf(
            CANONICAL_PREFIX,
            challenge.challengeId,
            challenge.kind,
            challenge.hostName,
            challenge.userName,
            challenge.commandSummary,
            challenge.nonceBase64URL,
            challenge.expiresAtMs.toString()
        ).joinToString("|")
        return canonical.toByteArray(StandardCharsets.UTF_8)
    }

    fun signChallenge(
        challenge: BioAuthChallengePayload,
        privateKey: PrivateKey,
        preparedSignature: Signature? = null
    ): String {
        val sig = preparedSignature ?: Signature.getInstance("SHA256withECDSA").apply {
            initSign(privateKey)
        }
        sig.update(canonicalPayloadBytes(challenge))
        return encodeBase64Url(sig.sign())
    }

    fun verifyChallengeSignature(
        challenge: BioAuthChallengePayload,
        signatureBase64URL: String,
        publicKey: PublicKey
    ): Boolean {
        val sigBytes = decodeBase64Url(signatureBase64URL) ?: return false
        return runCatching {
            val verifier = Signature.getInstance("SHA256withECDSA")
            verifier.initVerify(publicKey)
            verifier.update(canonicalPayloadBytes(challenge))
            verifier.verify(sigBytes)
        }.getOrDefault(false)
    }
}

sealed class RemoteAuthValidationResult {
    data object Valid : RemoteAuthValidationResult()
    data class Rejected(val code: String, val reason: String) : RemoteAuthValidationResult()
}

/**
 * `[FEAT-8]` Stateful 30-second expiry & single-use nonce replay guard (deterministic injectable clock for JVM tests).
 */
class RemoteAuthChallengeValidator(
    private val nowMsProvider: () -> Long = { System.currentTimeMillis() },
    private val maxReplayEntries: Int = 512
) {
    private val consumedChallengeIds = LinkedHashSet<String>()
    private val consumedNonces = LinkedHashSet<String>()
    private val replayOrder = ArrayDeque<Pair<String, String>>()

    @Synchronized
    fun validateIncoming(challenge: BioAuthChallengePayload): RemoteAuthValidationResult {
        val now = nowMsProvider()
        if (challenge.challengeId.isBlank() || challenge.challengeId.length > 96) {
            return RemoteAuthValidationResult.Rejected("INVALID_ID", "Invalid challenge identifier")
        }
        if (!RemoteAuthCanonicalSigner.isAllowedKind(challenge.kind)) {
            return RemoteAuthValidationResult.Rejected("INVALID_KIND", "Unsupported request kind '${challenge.kind}'")
        }
        val nonceBytes = RemoteAuthCanonicalSigner.decodeBase64Url(challenge.nonceBase64URL)
            ?: return RemoteAuthValidationResult.Rejected("INVALID_NONCE", "Malformed Base64URL nonce")
        if (nonceBytes.size !in 16..64) {
            return RemoteAuthValidationResult.Rejected("WEAK_NONCE", "Nonce entropy must be 128–512 bits")
        }
        if (challenge.challengeId in consumedChallengeIds || challenge.nonceBase64URL in consumedNonces) {
            return RemoteAuthValidationResult.Rejected("REPLAY_BLOCKED", "Single-use challenge or nonce already consumed")
        }
        val remainingMs = challenge.expiresAtMs - now
        if (remainingMs <= 0L) {
            return RemoteAuthValidationResult.Rejected("EXPIRED", "Challenge already expired")
        }
        if (remainingMs > RemoteAuthCanonicalSigner.MAX_ALLOWED_LIFETIME_MS) {
            return RemoteAuthValidationResult.Rejected("LIFETIME_EXCEEDED", "Challenge expiry exceeds 30s security window")
        }
        return RemoteAuthValidationResult.Valid
    }

    @Synchronized
    fun validateAndConsumeForSigning(challenge: BioAuthChallengePayload): RemoteAuthValidationResult {
        val res = validateIncoming(challenge)
        if (res is RemoteAuthValidationResult.Valid) {
            markConsumedLocked(challenge.challengeId, challenge.nonceBase64URL)
        }
        return res
    }

    @Synchronized
    fun markConsumed(challengeId: String, nonceBase64URL: String) {
        markConsumedLocked(challengeId, nonceBase64URL)
    }

    private fun markConsumedLocked(challengeId: String, nonceBase64URL: String) {
        consumedChallengeIds.add(challengeId)
        consumedNonces.add(nonceBase64URL)
        replayOrder.addLast(challengeId to nonceBase64URL)
        while (replayOrder.size > maxReplayEntries) {
            val (oldId, oldNonce) = replayOrder.removeFirst()
            consumedChallengeIds.remove(oldId)
            consumedNonces.remove(oldNonce)
        }
    }
}

data class PendingRemoteAuthChallenge(
    val challenge: BioAuthChallengePayload,
    val requesterDeviceId: String,
    val receivedAtMs: Long = System.currentTimeMillis()
)

sealed class RemoteAuthSubmissionResult {
    data class Approved(val challengeId: String, val biometricMethod: String) : RemoteAuthSubmissionResult()
    data class Rejected(val challengeId: String, val reason: String) : RemoteAuthSubmissionResult()
}

/**
 * `[FEAT-8]` Android receiver & biometric signing coordinator for Mac `sudo` / SSH challenges.
 * - Validates 30-second expiry and single-use nonce replay protection.
 * - Surfaces [RemoteAuthPromptActivity] for clear user inspection & `BiometricPrompt` gating.
 * - Signs canonical challenge bytes with hardware-backed ECDSA P-256 identity key (`IdentityStore`).
 * - Records every approval, denial, expiry, and replay attempt in the tamper-evident Security Audit Log (`[FEAT-18]`).
 */
class RemoteAuthChallengeHandler(
    context: Context,
    private val router: DroidLinkTransportRouter,
    private val privateKeyProvider: () -> PrivateKey,
    private val certificateFingerprintProvider: () -> String,
    private val onAuditEvent: (eventType: String, actor: String, details: String) -> Unit = { _, _, _ -> },
    private val validator: RemoteAuthChallengeValidator = RemoteAuthChallengeValidator(),
    private val promptLauncher: (Context, PendingRemoteAuthChallenge) -> Unit = { ctx, pending ->
        val intent = Intent(ctx, RemoteAuthPromptActivity::class.java).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
            putExtra(RemoteAuthPromptActivity.EXTRA_CHALLENGE_ID, pending.challenge.challengeId)
        }
        runCatching { ctx.startActivity(intent) }
    }
) : DroidLinkFeatureModule {

    private val appContext = context.applicationContext
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    override val handledTypes: Set<String> = setOf(MessageTypes.BIO_AUTH_CHALLENGE)

    private val _activeChallenge = MutableStateFlow<PendingRemoteAuthChallenge?>(null)
    val activeChallenge: StateFlow<PendingRemoteAuthChallenge?> = _activeChallenge.asStateFlow()

    override suspend fun handle(envelope: RawWireEnvelope) {
        if (envelope.type != MessageTypes.BIO_AUTH_CHALLENGE) return
        val challenge = runCatching {
            ProtocolCodec.decodePayload(envelope, BioAuthChallengePayload.serializer())
        }.getOrNull() ?: return

        when (val validation = validator.validateIncoming(challenge)) {
            is RemoteAuthValidationResult.Rejected -> {
                onAuditEvent(
                    "REMOTE_AUTH_REJECTED",
                    envelope.deviceId,
                    "code=${validation.code} id=${challenge.challengeId} kind=${challenge.kind}: ${validation.reason}"
                )
                sendResponse(
                    targetDeviceId = envelope.deviceId,
                    response = BioAuthResponsePayload(
                        challengeId = challenge.challengeId,
                        approved = false,
                        biometricMethod = "none",
                        reason = validation.reason
                    )
                )
                return
            }

            is RemoteAuthValidationResult.Valid -> {
                val pending = PendingRemoteAuthChallenge(
                    challenge = challenge,
                    requesterDeviceId = envelope.deviceId
                )
                _activeChallenge.value = pending
                onAuditEvent(
                    "REMOTE_AUTH_CHALLENGE_RECEIVED",
                    envelope.deviceId,
                    "kind=${challenge.kind} host=${challenge.hostName} user=${challenge.userName} cmd=${challenge.commandSummary.take(120)}"
                )
                promptLauncher(appContext, pending)
            }
        }
    }

    /**
     * Initializes an ECDSA P-256 `Signature` bound to the hardware-backed identity key for
     * `BiometricPrompt.CryptoObject` when supported by the Android Keystore key policy.
     */
    fun createPreparedSignatureForBiometric(): Signature? = runCatching {
        Signature.getInstance("SHA256withECDSA").apply {
            initSign(privateKeyProvider())
        }
    }.getOrNull()

    /**
     * Signs and submits an approved challenge ONLY after `BiometricPrompt` succeeded on Android.
     */
    suspend fun approvePendingChallenge(
        challengeId: String,
        biometricMethod: String = "biometric_strong",
        authenticatedSignature: Signature? = null
    ): RemoteAuthSubmissionResult {
        val pending = _activeChallenge.value
        if (pending == null || pending.challenge.challengeId != challengeId) {
            return RemoteAuthSubmissionResult.Rejected(challengeId, "No active challenge matching $challengeId")
        }
        _activeChallenge.value = null

        val challenge = pending.challenge
        when (val check = validator.validateAndConsumeForSigning(challenge)) {
            is RemoteAuthValidationResult.Rejected -> {
                onAuditEvent(
                    "REMOTE_AUTH_EXPIRED_OR_REPLAY",
                    pending.requesterDeviceId,
                    "code=${check.code} id=${challenge.challengeId}: ${check.reason}"
                )
                sendResponse(
                    targetDeviceId = pending.requesterDeviceId,
                    response = BioAuthResponsePayload(
                        challengeId = challenge.challengeId,
                        approved = false,
                        biometricMethod = "none",
                        reason = check.reason
                    )
                )
                return RemoteAuthSubmissionResult.Rejected(challengeId, check.reason)
            }

            is RemoteAuthValidationResult.Valid -> {
                val signatureB64 = runCatching {
                    RemoteAuthCanonicalSigner.signChallenge(
                        challenge = challenge,
                        privateKey = privateKeyProvider(),
                        preparedSignature = authenticatedSignature
                    )
                }.getOrElse { err ->
                    val msg = "ECDSA P-256 signing failed: ${err.message ?: "keystore error"}"
                    onAuditEvent("REMOTE_AUTH_SIGN_ERROR", pending.requesterDeviceId, msg)
                    sendResponse(
                        targetDeviceId = pending.requesterDeviceId,
                        response = BioAuthResponsePayload(
                            challengeId = challenge.challengeId,
                            approved = false,
                            biometricMethod = "none",
                            reason = msg
                        )
                    )
                    return RemoteAuthSubmissionResult.Rejected(challengeId, msg)
                }

                val fingerprint = certificateFingerprintProvider().lowercase()
                sendResponse(
                    targetDeviceId = pending.requesterDeviceId,
                    response = BioAuthResponsePayload(
                        challengeId = challenge.challengeId,
                        approved = true,
                        signatureBase64URL = signatureB64,
                        publicKeyFingerprint = fingerprint,
                        biometricMethod = biometricMethod,
                        reason = null
                    )
                )
                onAuditEvent(
                    "REMOTE_AUTH_APPROVED",
                    "user",
                    "kind=${challenge.kind} host=${challenge.hostName} method=$biometricMethod cmd=${challenge.commandSummary.take(120)}"
                )
                return RemoteAuthSubmissionResult.Approved(challengeId, biometricMethod)
            }
        }
    }

    /**
     * Denies or expires the active challenge cleanly and logs the outcome in the Security Audit Log.
     */
    suspend fun denyPendingChallenge(
        challengeId: String,
        reason: String = "Denied by user",
        expired: Boolean = false
    ) {
        val pending = _activeChallenge.value
        if (pending == null || pending.challenge.challengeId != challengeId) return
        _activeChallenge.value = null
        validator.markConsumed(pending.challenge.challengeId, pending.challenge.nonceBase64URL)

        onAuditEvent(
            if (expired) "REMOTE_AUTH_EXPIRED" else "REMOTE_AUTH_DENIED",
            if (expired) "system" else "user",
            "kind=${pending.challenge.kind} host=${pending.challenge.hostName} reason=$reason"
        )
        sendResponse(
            targetDeviceId = pending.requesterDeviceId,
            response = BioAuthResponsePayload(
                challengeId = pending.challenge.challengeId,
                approved = false,
                biometricMethod = "none",
                reason = reason
            )
        )
    }

    fun approveAsync(
        challengeId: String,
        biometricMethod: String,
        authenticatedSignature: Signature? = null,
        onComplete: (RemoteAuthSubmissionResult) -> Unit = {}
    ) {
        scope.launch {
            val res = approvePendingChallenge(challengeId, biometricMethod, authenticatedSignature)
            onComplete(res)
        }
    }

    fun denyAsync(
        challengeId: String,
        reason: String = "Denied by user",
        expired: Boolean = false,
        onComplete: () -> Unit = {}
    ) {
        scope.launch {
            denyPendingChallenge(challengeId, reason, expired)
            onComplete()
        }
    }

    private suspend fun sendResponse(targetDeviceId: String, response: BioAuthResponsePayload) {
        runCatching {
            router.send(
                type = MessageTypes.BIO_AUTH_RESPONSE,
                payload = response,
                serializer = BioAuthResponsePayload.serializer(),
                targetDeviceId = targetDeviceId
            )
        }
    }
}
