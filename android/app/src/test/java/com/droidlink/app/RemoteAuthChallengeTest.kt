// Built with DroidLink by Vaibhav Tripathi.
package com.droidlink.app

import android.app.Application
import androidx.test.core.app.ApplicationProvider
import com.droidlink.app.mirror.LaunchableAndroidApp
import com.droidlink.app.mirror.SingleAppLaunchDecision
import com.droidlink.app.mirror.SingleAppMirrorLauncher
import com.droidlink.app.mirror.SingleAppMirrorValidator
import com.droidlink.app.protocol.BioAuthChallengePayload
import com.droidlink.app.protocol.BioAuthResponsePayload
import com.droidlink.app.protocol.DroidLinkTransportRouter
import com.droidlink.app.protocol.MessageTypes
import com.droidlink.app.protocol.MirrorStartPayload
import com.droidlink.app.protocol.ProtocolCodec
import com.droidlink.app.protocol.RawWireEnvelope
import com.droidlink.app.protocol.SingleAppMirrorLaunchPayload
import com.droidlink.app.protocol.SingleAppMirrorStatusPayload
import com.droidlink.app.security.RemoteAuthCanonicalSigner
import com.droidlink.app.security.RemoteAuthChallengeHandler
import com.droidlink.app.security.RemoteAuthChallengeValidator
import com.droidlink.app.security.RemoteAuthSubmissionResult
import com.droidlink.app.security.RemoteAuthValidationResult
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.KSerializer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.ConscryptMode
import java.security.KeyPair
import java.security.KeyPairGenerator
import java.security.spec.ECGenParameterSpec
import java.util.concurrent.atomic.AtomicLong

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], application = Application::class)
@ConscryptMode(ConscryptMode.Mode.OFF)
class RemoteAuthChallengeTest {

    private class RecordingRouter : DroidLinkTransportRouter {
        override val localDeviceId: String = "android-batch7b-test"
        val sentFrames = mutableListOf<Pair<String, String>>()

        override suspend fun <T> send(
            type: String,
            payload: T,
            serializer: KSerializer<T>,
            targetDeviceId: String?
        ) {
            val encoded = ProtocolCodec.encodeEnvelope(
                type = type,
                deviceId = localDeviceId,
                targetDeviceId = targetDeviceId,
                payload = payload,
                serializer = serializer
            )
            synchronized(sentFrames) {
                sentFrames.add(type to encoded)
            }
        }
    }

    private fun generateEcP256KeyPair(): KeyPair {
        val kpg = KeyPairGenerator.getInstance("EC")
        kpg.initialize(ECGenParameterSpec("secp256r1"))
        return kpg.generateKeyPair()
    }

    private fun freshNonce(seedByte: Byte = 0x42): String {
        val bytes = ByteArray(32) { idx -> (seedByte.toInt() + idx).toByte() }
        return RemoteAuthCanonicalSigner.encodeBase64Url(bytes)
    }

    private fun <T> encodeEnvelope(
        type: String,
        payload: T,
        serializer: KSerializer<T>,
        deviceId: String = "mac-studio-7b"
    ): RawWireEnvelope {
        val raw = ProtocolCodec.encodeEnvelope(
            type = type,
            deviceId = deviceId,
            targetDeviceId = "android-batch7b-test",
            payload = payload,
            serializer = serializer
        )
        return ProtocolCodec.json.decodeFromString(RawWireEnvelope.serializer(), raw)
    }

    // MARK: - [FEAT-8] 30s Nonce Expiry, Replay Rejection & ECDSA P-256 Signature Verification

    @Test
    fun validatorEnforces30SecondExpiryLifetimeCapAndSingleUseReplayCache() {
        val clock = AtomicLong(1_750_000_000_000L)
        val validator = RemoteAuthChallengeValidator(nowMsProvider = { clock.get() })

        val validChallenge = BioAuthChallengePayload(
            challengeId = "chal-android-001",
            kind = "sudo",
            promptTitle = "Approve macOS sudo Command",
            commandSummary = "sudo softwareupdate -i -a",
            hostName = "MacBook-Pro.local",
            userName = "vaibhav",
            nonceBase64URL = freshNonce(0x11),
            expiresAtMs = clock.get() + 30_000L
        )
        assertEquals(RemoteAuthValidationResult.Valid, validator.validateIncoming(validChallenge))

        // Consume once -> succeeds; replay same challengeId -> REPLAY_BLOCKED
        assertEquals(RemoteAuthValidationResult.Valid, validator.validateAndConsumeForSigning(validChallenge))
        val replayId = validator.validateIncoming(validChallenge)
        assertTrue(replayId is RemoteAuthValidationResult.Rejected)
        assertEquals("REPLAY_BLOCKED", (replayId as RemoteAuthValidationResult.Rejected).code)

        // New challengeId but recycled nonce -> REPLAY_BLOCKED
        val recycledNonce = validChallenge.copy(challengeId = "chal-android-002")
        val replayNonce = validator.validateIncoming(recycledNonce)
        assertTrue(replayNonce is RemoteAuthValidationResult.Rejected)
        assertEquals("REPLAY_BLOCKED", (replayNonce as RemoteAuthValidationResult.Rejected).code)

        // Expired challenge (> 30s elapsed) -> EXPIRED
        val expChallenge = validChallenge.copy(
            challengeId = "chal-android-003",
            nonceBase64URL = freshNonce(0x22),
            expiresAtMs = clock.get() + 30_000L
        )
        clock.addAndGet(30_001L)
        val expiredRes = validator.validateIncoming(expChallenge)
        assertTrue(expiredRes is RemoteAuthValidationResult.Rejected)
        assertEquals("EXPIRED", (expiredRes as RemoteAuthValidationResult.Rejected).code)

        // Excessive lifetime (> 35s) -> LIFETIME_EXCEEDED
        val excessiveLifetime = validChallenge.copy(
            challengeId = "chal-android-004",
            nonceBase64URL = freshNonce(0x33),
            expiresAtMs = clock.get() + 120_000L
        )
        val lifetimeRes = validator.validateIncoming(excessiveLifetime)
        assertTrue(lifetimeRes is RemoteAuthValidationResult.Rejected)
        assertEquals("LIFETIME_EXCEEDED", (lifetimeRes as RemoteAuthValidationResult.Rejected).code)

        // Unsupported kind -> INVALID_KIND
        val badKind = validChallenge.copy(
            challengeId = "chal-android-005",
            kind = "shell_exec",
            nonceBase64URL = freshNonce(0x44),
            expiresAtMs = clock.get() + 20_000L
        )
        val badKindRes = validator.validateIncoming(badKind)
        assertTrue(badKindRes is RemoteAuthValidationResult.Rejected)
        assertEquals("INVALID_KIND", (badKindRes as RemoteAuthValidationResult.Rejected).code)
    }

    @Test
    fun canonicalEcdsaP256SignerVerifiesValidSignatureAndRejectsTampering() {
        val kp = generateEcP256KeyPair()
        val otherKp = generateEcP256KeyPair()

        val challenge = BioAuthChallengePayload(
            challengeId = "chal-sign-001",
            kind = "ssh",
            promptTitle = "Approve SSH Key Operation",
            commandSummary = "ssh deploy@prod.internal",
            hostName = "Mac-Studio",
            userName = "vaibhav",
            nonceBase64URL = freshNonce(0x55),
            expiresAtMs = 1_750_000_030_000L
        )

        val sigB64 = RemoteAuthCanonicalSigner.signChallenge(challenge, kp.private)
        assertTrue(RemoteAuthCanonicalSigner.verifyChallengeSignature(challenge, sigB64, kp.public))

        // Different key fails verification
        assertFalse(RemoteAuthCanonicalSigner.verifyChallengeSignature(challenge, sigB64, otherKp.public))

        // Tampered command summary fails verification
        val tamperedCmd = challenge.copy(commandSummary = "ssh root@prod.internal")
        assertFalse(RemoteAuthCanonicalSigner.verifyChallengeSignature(tamperedCmd, sigB64, kp.public))

        // Tampered nonce fails verification
        val tamperedNonce = challenge.copy(nonceBase64URL = freshNonce(0x77))
        assertFalse(RemoteAuthCanonicalSigner.verifyChallengeSignature(tamperedNonce, sigB64, kp.public))
    }

    @Test
    fun remoteAuthChallengeHandlerSignsApprovedChallengeLogsAuditAndBlocksExpiredOrDenied() = runBlocking {
        val context = ApplicationProvider.getApplicationContext<Application>()
        val router = RecordingRouter()
        val kp = generateEcP256KeyPair()
        val clock = AtomicLong(1_750_000_000_000L)
        val validator = RemoteAuthChallengeValidator(nowMsProvider = { clock.get() })
        val auditEvents = mutableListOf<Triple<String, String, String>>()
        var launchedChallengeId: String? = null

        val handler = RemoteAuthChallengeHandler(
            context = context,
            router = router,
            privateKeyProvider = { kp.private },
            certificateFingerprintProvider = { "a".repeat(64) },
            onAuditEvent = { t, a, d -> auditEvents.add(Triple(t, a, d)) },
            validator = validator,
            promptLauncher = { _, pending -> launchedChallengeId = pending.challenge.challengeId }
        )

        val challenge = BioAuthChallengePayload(
            challengeId = "chal-e2e-001",
            kind = "sudo",
            promptTitle = "Approve macOS sudo Command",
            commandSummary = "sudo pfctl -s info",
            hostName = "MacBook-Pro",
            userName = "vaibhav",
            nonceBase64URL = freshNonce(0x61),
            expiresAtMs = clock.get() + 30_000L
        )
        handler.handle(encodeEnvelope(MessageTypes.BIO_AUTH_CHALLENGE, challenge, BioAuthChallengePayload.serializer()))

        assertEquals("chal-e2e-001", launchedChallengeId)
        assertNotNull(handler.activeChallenge.value)

        // User authenticates with BiometricPrompt -> signs and transmits response
        clock.addAndGet(5_000L)
        val result = handler.approvePendingChallenge("chal-e2e-001", biometricMethod = "biometric_strong")
        assertTrue(result is RemoteAuthSubmissionResult.Approved)
        assertNull(handler.activeChallenge.value)

        val sentResponseEnv = ProtocolCodec.json.decodeFromString(
            RawWireEnvelope.serializer(),
            router.sentFrames.last().second
        )
        assertEquals(MessageTypes.BIO_AUTH_RESPONSE, sentResponseEnv.type)
        val responsePayload = ProtocolCodec.decodePayload(sentResponseEnv, BioAuthResponsePayload.serializer())
        assertTrue(responsePayload.approved)
        assertNotNull(responsePayload.signatureBase64URL)
        assertTrue(
            RemoteAuthCanonicalSigner.verifyChallengeSignature(
                challenge = challenge,
                signatureBase64URL = responsePayload.signatureBase64URL!!,
                publicKey = kp.public
            )
        )
        assertTrue(auditEvents.any { it.first == "REMOTE_AUTH_APPROVED" })

        // Replaying the exact same challenge over the wire is rejected immediately without launching prompt
        launchedChallengeId = null
        handler.handle(encodeEnvelope(MessageTypes.BIO_AUTH_CHALLENGE, challenge, BioAuthChallengePayload.serializer()))
        assertNull(launchedChallengeId)
        assertTrue(auditEvents.any { it.first == "REMOTE_AUTH_REJECTED" && it.third.contains("REPLAY_BLOCKED") })
    }

    // MARK: - [FEAT-9] Single-App Mirror Package Allowlist & Privacy Shield Exclusion

    @Test
    fun singleAppMirrorValidatorEnforcesPackageAllowlistAndPrivacyShieldExclusions() {
        val installed = setOf("com.whatsapp", "org.telegram.messenger", "com.agilebits.onepassword")
        val sensitive = setOf("com.agilebits.onepassword")

        assertTrue(SingleAppMirrorValidator.isValidPackageName("com.whatsapp"))
        assertFalse(SingleAppMirrorValidator.isValidPackageName("invalid"))
        assertFalse(SingleAppMirrorValidator.isValidPackageName("com.bad;rm -rf /"))

        // Allowed normal app
        val ok = SingleAppMirrorValidator.evaluateLaunchPolicy(
            packageName = "com.whatsapp",
            installedLaunchablePackages = installed,
            isSensitivePackage = { it in sensitive }
        )
        assertEquals(SingleAppLaunchDecision.Allowed("com.whatsapp"), ok)

        // Privacy Shield blocks password manager / banking app
        val blockedPrivacy = SingleAppMirrorValidator.evaluateLaunchPolicy(
            packageName = "com.agilebits.onepassword",
            installedLaunchablePackages = installed,
            isSensitivePackage = { it in sensitive }
        )
        assertTrue(blockedPrivacy is SingleAppLaunchDecision.Blocked)
        assertEquals("PRIVACY_EXCLUDED", (blockedPrivacy as SingleAppLaunchDecision.Blocked).code)

        // Uninstalled package blocked
        val blockedMissing = SingleAppMirrorValidator.evaluateLaunchPolicy(
            packageName = "com.example.missing",
            installedLaunchablePackages = installed,
            isSensitivePackage = { it in sensitive }
        )
        assertTrue(blockedMissing is SingleAppLaunchDecision.Blocked)
        assertEquals("NOT_INSTALLED", (blockedMissing as SingleAppLaunchDecision.Blocked).code)
    }

    @Test
    fun singleAppMirrorLauncherRespectsPrivacyShieldAndCoordinatesMirrorSession() = runBlocking {
        val context = ApplicationProvider.getApplicationContext<Application>()
        val router = RecordingRouter()
        val auditEvents = mutableListOf<Triple<String, String, String>>()
        val startedApps = mutableListOf<String>()
        var requestedMirrorPayload: MirrorStartPayload? = null

        val launcher = SingleAppMirrorLauncher(
            context = context,
            router = router,
            isSensitivePackage = { pkg -> pkg == "com.agilebits.onepassword" },
            onRequestMirrorSession = { cfg, _ -> requestedMirrorPayload = cfg },
            onAuditEvent = { t, a, d -> auditEvents.add(Triple(t, a, d)) },
            installedAppsProvider = {
                listOf(
                    LaunchableAndroidApp("com.whatsapp", "WhatsApp"),
                    LaunchableAndroidApp("com.agilebits.onepassword", "1Password")
                )
            },
            activityStarter = { _, pkg ->
                startedApps.add(pkg)
                true
            }
        )

        // 1. Sensitive app blocked -> does not start app, sends active=false status, logs audit
        val blockedStatus = launcher.launchPackageForMirror(
            request = SingleAppMirrorLaunchPayload(
                sessionId = "sess-blocked",
                packageName = "com.agilebits.onepassword"
            ),
            requesterDeviceId = "mac-studio-7b"
        )
        assertFalse(blockedStatus.active)
        assertTrue(blockedStatus.errorMessage?.contains("Privacy Shield") == true)
        assertTrue(startedApps.isEmpty())
        assertNull(requestedMirrorPayload)
        assertTrue(auditEvents.any { it.first == "SINGLE_APP_MIRROR_BLOCKED" })

        // 2. Allowed app launches cleanly & coordinates Zero-ADB mirror session
        val launchedStatus = launcher.launchPackageForMirror(
            request = SingleAppMirrorLaunchPayload(
                sessionId = "sess-whatsapp",
                packageName = "com.whatsapp",
                fps = 60,
                bitrateBps = 8_000_000
            ),
            requesterDeviceId = "mac-studio-7b"
        )
        assertTrue(launchedStatus.active)
        assertEquals("com.whatsapp", launchedStatus.packageName)
        assertEquals(listOf("com.whatsapp"), startedApps)
        assertNotNull(requestedMirrorPayload)
        assertEquals(60, requestedMirrorPayload?.fps)

        val lastEnv = ProtocolCodec.json.decodeFromString(
            RawWireEnvelope.serializer(),
            router.sentFrames.last().second
        )
        assertEquals(MessageTypes.SINGLE_APP_MIRROR_STATUS, lastEnv.type)
        val wireStatus = ProtocolCodec.decodePayload(lastEnv, SingleAppMirrorStatusPayload.serializer())
        assertTrue(wireStatus.active)
        assertEquals("com.whatsapp", wireStatus.packageName)
    }
}
