package com.droidlink.app

import androidx.room.Room
import androidx.test.core.app.ApplicationProvider
import com.droidlink.app.diagnostics.DiagnosticBundleRedactor
import com.droidlink.app.diagnostics.DiagnosticsHealthModule
import com.droidlink.app.diagnostics.DiagnosticsTelemetrySnapshot
import com.droidlink.app.power.EcoPowerInput
import com.droidlink.app.power.EcoPowerProfile
import com.droidlink.app.power.EcoPowerState
import com.droidlink.app.power.EcoPowerStateMachine
import com.droidlink.app.productivity.BrowserHandoffUrlGuard
import com.droidlink.app.productivity.SmartOtpAndHandoffModule
import com.droidlink.app.productivity.SmartOtpParser
import com.droidlink.app.productivity.db.DroidLinkProductivityDatabase
import com.droidlink.app.productivity.db.OfflineQueueEntity
import com.droidlink.app.protocol.BrowserTabHandoffPayload
import com.droidlink.app.protocol.DiagnosticsReportPayload
import com.droidlink.app.protocol.DroidLinkAppMetadata
import com.droidlink.app.protocol.DroidLinkCapabilities
import com.droidlink.app.protocol.DroidLinkTransportRouter
import com.droidlink.app.protocol.EcoPowerConfigPayload
import com.droidlink.app.protocol.EcoPowerStatusPayload
import com.droidlink.app.protocol.MessageTypes
import com.droidlink.app.protocol.PrivacyBlackoutStatusPayload
import com.droidlink.app.protocol.ProtocolCodec
import com.droidlink.app.protocol.QuickNoteItem
import com.droidlink.app.proximity.BlePowerMode
import com.droidlink.app.security.AuditChainVerifier
import com.droidlink.app.security.LanStrictModeGuard
import com.droidlink.app.security.PrivacyShieldEngine
import com.droidlink.app.security.RemoteFileBiometricGate
import com.droidlink.app.sync.OfflineQueueEngine
import kotlinx.coroutines.delay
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
import java.io.File

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], application = android.app.Application::class)
@ConscryptMode(ConscryptMode.Mode.OFF)
class Batch2CoreEnginesTest {

    private class RecordingRouter : DroidLinkTransportRouter {
        override val localDeviceId: String = "android-batch2-test"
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
            sentFrames.add(type to encoded)
        }
    }

    // =========================================================================
    // [FEAT-12] Smart Eco Power FSM across all 4 states and 3 profiles
    // =========================================================================

    @Test
    fun `FEAT-12 EcoPowerStateMachine transitions cleanly across ACTIVE_SESSION, CONNECTED_IDLE, SCREEN_OFF_STANDBY, and AWAY_DEEP_SLEEP`() {
        val fsm = EcoPowerStateMachine(
            connectedIdleThresholdMs = 90_000L,
            awayDeepSleepThresholdMs = 300_000L
        )
        val t0 = 1_000_000L

        // 1. Active transfer/stream -> ACTIVE_SESSION (10s ping / 28s timeout, wakeLock eligible)
        val active = fsm.evaluate(
            EcoPowerInput(
                profile = EcoPowerProfile.BALANCED_AUTO,
                isConnected = true,
                isScreenOn = true,
                hasActiveStreamOrTransfer = true,
                lastActivityMs = t0,
                lastConnectedMs = t0,
                nowMs = t0
            )
        )
        assertEquals(EcoPowerState.ACTIVE_SESSION, active.nextState)
        assertEquals(10_000L, active.policy.websocketPingIntervalMs)
        assertEquals(28_000L, active.policy.websocketPongTimeoutMs)
        assertTrue(active.policy.wakeLockEligible)

        // 2. Connected idle (>90s inactive) -> CONNECTED_IDLE (40s ping / 100s timeout, discovery silent)
        val idle = fsm.evaluate(
            EcoPowerInput(
                profile = EcoPowerProfile.BALANCED_AUTO,
                isConnected = true,
                isScreenOn = true,
                hasActiveStreamOrTransfer = false,
                lastActivityMs = t0,
                lastConnectedMs = t0,
                nowMs = t0 + 120_000L
            )
        )
        assertEquals(EcoPowerState.CONNECTED_IDLE, idle.nextState)
        assertEquals(40_000L, idle.policy.websocketPingIntervalMs)
        assertEquals(100_000L, idle.policy.websocketPongTimeoutMs)
        assertFalse(idle.policy.discoveryActiveAllowed)
        assertFalse(idle.policy.wakeLockEligible)

        // 3. Screen off while connected -> SCREEN_OFF_STANDBY (LOW_POWER BLE, 40s ping, observers paused)
        val screenOff = fsm.evaluate(
            EcoPowerInput(
                profile = EcoPowerProfile.BALANCED_AUTO,
                isConnected = true,
                isScreenOn = false,
                hasActiveStreamOrTransfer = false,
                lastActivityMs = t0,
                lastConnectedMs = t0,
                nowMs = t0 + 130_000L
            )
        )
        assertEquals(EcoPowerState.SCREEN_OFF_STANDBY, screenOff.nextState)
        assertEquals(BlePowerMode.SCREEN_OFF_LOW_POWER, screenOff.policy.blePowerMode)
        assertFalse(screenOff.policy.backgroundObserversEnabled)
        assertFalse(screenOff.policy.clipboardBackgroundSyncEnabled)

        // 4. Disconnected, screen off, away >5 min (no BLE peer) -> AWAY_DEEP_SLEEP
        val deepSleep = fsm.evaluate(
            EcoPowerInput(
                profile = EcoPowerProfile.BALANCED_AUTO,
                isConnected = false,
                isScreenOn = false,
                hasActiveStreamOrTransfer = false,
                lastActivityMs = t0,
                lastConnectedMs = t0,
                lastPeerBleRssiDbm = null,
                lastPeerBleSeenMs = 0L,
                nowMs = t0 + 500_000L
            )
        )
        assertEquals(EcoPowerState.AWAY_DEEP_SLEEP, deepSleep.nextState)
        assertEquals(BlePowerMode.DEEP_SLEEP_PAUSED, deepSleep.policy.blePowerMode)

        // 5. ULTRA_ECO profile reduces CONNECTED_IDLE BLE to SCREEN_OFF_LOW_POWER
        val ultraEcoPolicy = EcoPowerStateMachine.policyFor(EcoPowerState.CONNECTED_IDLE, EcoPowerProfile.ULTRA_ECO)
        assertEquals(BlePowerMode.SCREEN_OFF_LOW_POWER, ultraEcoPolicy.blePowerMode)
    }

    // =========================================================================
    // [FEAT-18] Privacy Shield, Auto-Expire, LAN-Only, Biometric Gate & Audit Log
    // =========================================================================

    @Test
    fun `FEAT-18 PrivacyShield blocks password managers and banking apps, triggers blackout, enforces LAN-only, biometric gate, and tamper-evident audit log`() = runBlocking {
        val ctx = ApplicationProvider.getApplicationContext<android.content.Context>()
        val db = Room.inMemoryDatabaseBuilder(ctx, DroidLinkProductivityDatabase::class.java)
            .allowMainThreadQueries()
            .build()
        val router = RecordingRouter()
        var revokedPeer: String? = null
        var terminatedPeer: String? = null

        val shield = PrivacyShieldEngine(
            context = ctx,
            router = router,
            auditLogDao = db.securityAuditLogDao(),
            onRevokeTrustStores = { revokedPeer = it },
            onTerminateActiveSession = { id, _ -> terminatedPeer = id }
        )

        // Sensitive package detection (password managers + banking/UPI)
        assertTrue(shield.isSensitivePackage("com.x8bit.bitwarden"))
        assertTrue(shield.isSensitivePackage("com.phonepe.app"))
        assertTrue(shield.isSensitivePackage("com.google.android.apps.nbu.paisa.user"))
        assertFalse(shield.isSensitivePackage("com.android.chrome"))

        // Focusing Bitwarden blocks clipboard sync and signals Mirror Privacy Blackout
        shield.onForegroundPackageChanged("com.x8bit.bitwarden")
        assertTrue(shield.shouldBlockClipboardSync())
        assertTrue(shield.state.value.isMirrorBlackoutActive)

        // Leaving Bitwarden restores normal clipboard & mirror sync
        shield.onForegroundPackageChanged("com.android.chrome")
        assertFalse(shield.shouldBlockClipboardSync())
        assertFalse(shield.state.value.isMirrorBlackoutActive)

        // LAN-Only Strict Mode blocks public WAN IPs and permits RFC1918 / loopback
        assertTrue(LanStrictModeGuard.isHostAllowedInStrictLan("192.168.1.42"))
        assertTrue(LanStrictModeGuard.isHostAllowedInStrictLan("10.0.0.5"))
        assertTrue(LanStrictModeGuard.isHostAllowedInStrictLan("127.0.0.1"))
        assertFalse(LanStrictModeGuard.isHostAllowedInStrictLan("8.8.8.8"))
        assertFalse(LanStrictModeGuard.isHostAllowedInStrictLan("100.64.0.9"))

        shield.setLanOnlyStrictMode(true)
        assertTrue(shield.isHostPermitted("192.168.1.42"))
        assertFalse(shield.isHostPermitted("100.64.0.9"))

        // Optional BiometricPrompt gate for remote file access
        var now = 10_000L
        val gate = RemoteFileBiometricGate(requireBiometricProvider = { true }, approvalTtlMs = 60_000L)
        assertFalse(gate.isAccessAuthorized("mac-1", nowMs = now))
        gate.grantBiometricApproval("mac-1", nowMs = now)
        assertTrue(gate.isAccessAuthorized("mac-1", nowMs = now))
        now += 65_000L
        assertFalse("Biometric grant must expire cleanly after TTL", gate.isAccessAuthorized("mac-1", nowMs = now))

        // Remote Session Revocation terminates session & wipes trust stores
        shield.revokeRemoteSession("mac-stolen", reason = "Lost device")

        // Give async Room audit writes & revocation callback a moment to flush
        delay(200L)
        assertEquals("mac-stolen", revokedPeer)
        assertEquals("mac-stolen", terminatedPeer)
        val entries = db.securityAuditLogDao().getAllOrdered()
        assertTrue("Expected tamper-evident audit entries, found ${entries.size}", entries.size >= 3)
        assertTrue("Intact hash chain must verify", AuditChainVerifier.verifyChain(entries))

        // Tampering any record breaks chain verification immediately
        val tampered = entries.toMutableList()
        tampered[0] = tampered[0].copy(details = "Tampered detail")
        assertFalse("Tampered audit chain must fail verification", AuditChainVerifier.verifyChain(tampered))

        db.close()
    }

    // =========================================================================
    // [FEAT-19] Smart OTP Auto-Fill, Browser Tab Handoff & Offline Queueing
    // =========================================================================

    @Test
    fun `FEAT-19 SmartOtpParser extracts OTPs, honors banking exclusion toggle, and BrowserHandoffUrlGuard blocks unsafe schemes`() {
        val githubOtp = SmartOtpParser.parse(
            sender = "GitHub",
            body = "Your GitHub verification code is 482910. Valid for 5 minutes.",
            excludeBankingOtp = true,
            nowMs = 1_000L
        )
        assertNotNull(githubOtp)
        assertEquals("482910", githubOtp!!.code)
        assertFalse(githubOtp.isBankingOrUpi)
        assertEquals(61_000L, githubOtp.expiresAtMs)

        // Banking/UPI OTP blocked when excludeBankingOtp = true
        val blockedBankOtp = SmartOtpParser.parse(
            sender = "HDFCBK",
            body = "123456 is your OTP for UPI transaction of Rs 5000 on HDFC Bank.",
            excludeBankingOtp = true,
            nowMs = 1_000L
        )
        assertNull("Banking OTP must be blocked when excludeBankingOtp is enabled", blockedBankOtp)

        // Banking/UPI OTP allowed when excludeBankingOtp = false
        val allowedBankOtp = SmartOtpParser.parse(
            sender = "HDFCBK",
            body = "123456 is your OTP for UPI transaction of Rs 5000 on HDFC Bank.",
            excludeBankingOtp = false,
            nowMs = 1_000L
        )
        assertNotNull(allowedBankOtp)
        assertEquals("123456", allowedBankOtp!!.code)
        assertTrue(allowedBankOtp.isBankingOrUpi)

        // Non-OTP SMS ignored
        assertNull(SmartOtpParser.parse("Mom", "Call me at 7pm please", excludeBankingOtp = false))

        // Browser Handoff strict URL guard
        assertEquals("https://github.com/akarsh-tiwari", BrowserHandoffUrlGuard.sanitizeHttpUrl("https://github.com/akarsh-tiwari"))
        assertNull(BrowserHandoffUrlGuard.sanitizeHttpUrl("javascript:alert(1)"))
        assertNull(BrowserHandoffUrlGuard.sanitizeHttpUrl("file:///etc/passwd"))
        assertNull(BrowserHandoffUrlGuard.sanitizeHttpUrl("intent://scan/#Intent;end"))
    }

    @Test
    fun `FEAT-19 OfflineQueueEngine persists notes, links, and files in Room with SHA-256 verification and silent reconnect flush`() = runBlocking {
        val ctx = ApplicationProvider.getApplicationContext<android.content.Context>()
        val db = Room.inMemoryDatabaseBuilder(ctx, DroidLinkProductivityDatabase::class.java)
            .allowMainThreadQueries()
            .build()
        val router = RecordingRouter()
        val deliveredFiles = mutableListOf<String>()
        var clock = 100_000L

        val queue = OfflineQueueEngine(
            dao = db.offlineQueueDao(),
            router = router,
            onDeliverQueuedFile = { file, _, _, _, _ ->
                deliveredFiles.add(file.name)
                true
            },
            clockMs = { clock }
        )

        val validFile = File.createTempFile("droidlink_valid_", ".txt", ctx.cacheDir).apply {
            writeText("Deterministic SHA-256 payload for offline queue test")
        }
        val tamperedFile = File.createTempFile("droidlink_tampered_", ".txt", ctx.cacheDir).apply {
            writeText("Original content before tamper")
        }

        // Enqueue note, link (with idempotency dedupe), valid file, and soon-to-be-tampered file
        queue.enqueueQuickNote(QuickNoteItem("n1", "Meeting", "Action items", updatedAtMs = clock), targetDeviceId = "mac-1")
        val link1 = queue.enqueueLink("https://developer.android.com", "Android Docs", targetDeviceId = "mac-1")
        val link2 = queue.enqueueLink("https://developer.android.com", "Android Docs", targetDeviceId = "mac-1")
        assertEquals("Idempotency key must prevent duplicate offline queue items", link1.operationId, link2.operationId)

        queue.enqueueFile(validFile, targetDeviceId = "mac-1")
        val tamperedEntry = queue.enqueueFile(tamperedFile, targetDeviceId = "mac-1")
        assertEquals(4, queue.pendingCount())

        // Mutate tampered file on disk BEFORE reconnect flush -> SHA-256 mismatch must dead-letter it!
        tamperedFile.writeText("CORRUPTED CONTENT")

        val summary = queue.flushDueItems(peerDeviceId = "mac-1")
        assertEquals(4, summary.attempted)
        assertEquals(3, summary.delivered)
        assertEquals(1, summary.deadLettered)
        assertEquals(listOf(validFile.name), deliveredFiles)

        val deadItem = db.offlineQueueDao().getById(tamperedEntry.operationId)
        assertEquals(OfflineQueueEntity.STATUS_DEAD_LETTER, deadItem?.status)
        assertTrue(deadItem?.lastError?.contains("SHA-256") == true)

        // Verify exponential backoff schedule matches 2s -> 4s -> 8s -> 20s -> 60s (1-based attempts)
        assertEquals(2_000L, OfflineQueueEngine.retryBackoffMs(1))
        assertEquals(4_000L, OfflineQueueEngine.retryBackoffMs(2))
        assertEquals(8_000L, OfflineQueueEngine.retryBackoffMs(3))
        assertEquals(20_000L, OfflineQueueEngine.retryBackoffMs(4))
        assertEquals(60_000L, OfflineQueueEngine.retryBackoffMs(5))

        validFile.delete()
        tamperedFile.delete()
        db.close()
    }

    @Test
    fun `FEAT-19 SmartOtpAndHandoffModule queues browser handoff offline when disconnected`() = runBlocking {
        val ctx = ApplicationProvider.getApplicationContext<android.content.Context>()
        val db = Room.inMemoryDatabaseBuilder(ctx, DroidLinkProductivityDatabase::class.java)
            .allowMainThreadQueries()
            .build()
        val router = RecordingRouter()
        val offlineQueue = OfflineQueueEngine(dao = db.offlineQueueDao(), router = router)

        val module = SmartOtpAndHandoffModule(
            context = ctx,
            router = router,
            isConnectedProvider = { false },
            offlineQueueEngineProvider = { offlineQueue }
        )

        assertTrue(module.handoffBrowserTabToMac("https://kotlinlang.org", "Kotlin", targetDeviceId = "mac-1"))
        val deadline = System.currentTimeMillis() + 3_000L
        while (offlineQueue.pendingCount() < 1 && System.currentTimeMillis() < deadline) {
            delay(25L)
        }
        assertEquals(1, offlineQueue.pendingCount())
        db.close()
    }

    // =========================================================================
    // [FEAT-17] Diagnostics Redaction & Batch 2 Protocol V2/V3 Envelopes
    // =========================================================================

    @Test
    fun `FEAT-17 DiagnosticBundleRedactor strips secrets and DiagnosticsHealthModule produces privacy-safe JSON bundle`() {
        val dirty = """
            -----BEGIN PRIVATE KEY-----
            MIIEvgIBADANBgkqhkiG9w0BAQEFAASCBKgwggSkAgEAAoIBAQ==
            -----END PRIVATE KEY-----
            Authorization: Bearer super_secret_token_999
            qrToken=abcd1234efgh5678
            User email: alice@example.com phone: +1-555-234-5678
            OTP code: 749201
        """.trimIndent()

        val clean = DiagnosticBundleRedactor.redact(dirty)
        assertFalse(clean.contains("MIIEvgIBADAN"))
        assertFalse(clean.contains("super_secret_token_999"))
        assertFalse(clean.contains("alice@example.com"))
        assertFalse(clean.contains("749201"))
        assertTrue(clean.contains("[REDACTED_PRIVATE_KEY]"))
        assertTrue(clean.contains("[REDACTED_EMAIL]"))

        val ctx = ApplicationProvider.getApplicationContext<android.content.Context>()
        val router = RecordingRouter()
        val diag = DiagnosticsHealthModule(
            context = ctx,
            router = router,
            telemetryProvider = {
                DiagnosticsTelemetrySnapshot(
                    transportMode = "Wi-Fi / LAN",
                    mtlsVerified = true,
                    peerFingerprintPrefix = "AABBCCDD1122",
                    rttMs = 4.2,
                    ecoPowerState = EcoPowerState.CONNECTED_IDLE.wireValue,
                    ecoPowerProfile = EcoPowerProfile.BALANCED_AUTO.wireValue,
                    bleActive = true,
                    pendingOfflineQueueCount = 2
                )
            },
            recentLogsProvider = { listOf("Connected Bearer secret123 user=bob@test.org") }
        )
        val bundleJson = diag.buildSanitizedBundleJson(includeRecentLogs = true)
        assertTrue(bundleJson.contains("Wi-Fi / LAN"))
        assertTrue(bundleJson.contains(EcoPowerState.CONNECTED_IDLE.wireValue))
        assertFalse(bundleJson.contains("secret123"))
        assertFalse(bundleJson.contains("bob@test.org"))
    }

    @Test
    fun `Protocol V2-V3 Batch 2 envelopes round-trip cleanly with 3_1_0 version and capabilities`() {
        assertEquals("3.1.0", DroidLinkAppMetadata.APP_VERSION)
        assertTrue(DroidLinkCapabilities.PRIVACY_BLACKOUT_V3 in DroidLinkCapabilities.defaultFullV3)
        assertTrue(DroidLinkCapabilities.OFFLINE_QUEUE_V3 in DroidLinkCapabilities.defaultFullV3)
        assertTrue(DroidLinkCapabilities.BROWSER_TAB_HANDOFF_V3 in DroidLinkCapabilities.defaultFullV3)
        assertTrue(DroidLinkCapabilities.DIAGNOSTICS_HEALTH_V3 in DroidLinkCapabilities.defaultFullV3)
        assertTrue(DroidLinkCapabilities.ECO_POWER_FSM_V3 in DroidLinkCapabilities.defaultFullV3)

        val ecoJson = ProtocolCodec.encodeEnvelope(
            type = MessageTypes.ECO_POWER_STATUS,
            deviceId = "android-1",
            payload = EcoPowerStatusPayload(
                state = "screen_off_standby",
                profile = "balanced_auto",
                heartbeatIntervalMs = 40_000,
                bleScanIntervalMs = 30_000,
                reason = "Screen off"
            ),
            serializer = EcoPowerStatusPayload.serializer()
        )
        val decodedEco = ProtocolCodec.decodePayload(ProtocolCodec.decodeRaw(ecoJson), EcoPowerStatusPayload.serializer())
        assertEquals("screen_off_standby", decodedEco.state)
        assertEquals(40_000, decodedEco.heartbeatIntervalMs)

        val blackoutJson = ProtocolCodec.encodeEnvelope(
            type = MessageTypes.PRIVACY_BLACKOUT_STATUS,
            deviceId = "android-1",
            payload = PrivacyBlackoutStatusPayload(active = true, previousBrightnessPercent = 70, supported = true),
            serializer = PrivacyBlackoutStatusPayload.serializer()
        )
        val decodedBlackout = ProtocolCodec.decodePayload(
            ProtocolCodec.decodeRaw(blackoutJson),
            PrivacyBlackoutStatusPayload.serializer()
        )
        assertTrue(decodedBlackout.active)

        val tabJson = ProtocolCodec.encodeEnvelope(
            type = MessageTypes.BROWSER_TAB_HANDOFF,
            deviceId = "android-1",
            payload = BrowserTabHandoffPayload(
                url = "https://example.com",
                title = "Example",
                browserName = "Chrome",
                sourcePlatform = "android"
            ),
            serializer = BrowserTabHandoffPayload.serializer()
        )
        val decodedTab = ProtocolCodec.decodePayload(ProtocolCodec.decodeRaw(tabJson), BrowserTabHandoffPayload.serializer())
        assertEquals("https://example.com", decodedTab.url)

        val cfgJson = ProtocolCodec.encodeEnvelope(
            type = MessageTypes.ECO_POWER_CONFIG,
            deviceId = "mac-1",
            payload = EcoPowerConfigPayload(profile = "ultra_eco", autoSleepEnabled = true, lowBatteryThresholdPercent = 20),
            serializer = EcoPowerConfigPayload.serializer()
        )
        assertEquals("ultra_eco", ProtocolCodec.decodePayload(ProtocolCodec.decodeRaw(cfgJson), EcoPowerConfigPayload.serializer()).profile)

        val reportJson = ProtocolCodec.encodeEnvelope(
            type = MessageTypes.DIAGNOSTICS_REPORT,
            deviceId = "android-1",
            payload = DiagnosticsReportPayload(
                requestId = "diag-req-1",
                appVersion = "3.1.0",
                protocolVersion = 2,
                transportMode = "USB",
                rttMs = 1.5,
                ecoPowerState = "active_session"
            ),
            serializer = DiagnosticsReportPayload.serializer()
        )
        assertEquals("3.1.0", ProtocolCodec.decodePayload(ProtocolCodec.decodeRaw(reportJson), DiagnosticsReportPayload.serializer()).appVersion)
    }
}
