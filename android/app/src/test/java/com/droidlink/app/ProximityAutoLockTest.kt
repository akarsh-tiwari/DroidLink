package com.droidlink.app

import com.droidlink.app.protocol.DroidLinkPorts
import com.droidlink.app.protocol.MessageTypes
import com.droidlink.app.protocol.ProtocolCodec
import com.droidlink.app.protocol.ProximityLockConfigPayload
import com.droidlink.app.protocol.ProximityUnlockChallengePayload
import com.droidlink.app.protocol.ProximityUnlockResponsePayload
import com.droidlink.app.protocol.ReverseAudioStartPayload
import com.droidlink.app.protocol.TrackpadStartPayload
import com.droidlink.app.protocol.VirtualMicStatusPayload
import com.droidlink.app.proximity.ProximityLockAction
import com.droidlink.app.proximity.ProximityLockPolicy
import com.droidlink.app.proximity.ProximityLockState
import com.droidlink.app.proximity.ProximityLockStateMachine
import com.droidlink.app.proximity.ProximityUnlockCrypto
import com.droidlink.app.proximity.RssiKalmanFilter
import com.macconnect.app.protocol.WireProtocol
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ProximityAutoLockTest {

    @Test
    fun `kalman plus moving average filter suppresses multipath spikes and converges on sustained walk-away`() {
        val filter = RssiKalmanFilter()

        // Establish steady near desk signal around -54 dBm
        var estimate = 0.0
        repeat(8) {
            estimate = filter.update(-54)
        }
        assertTrue("Expected steady estimate near -54 dBm, got $estimate", estimate in -56.0..-52.0)

        // Single multipath dropout spike (-96 dBm) must NOT plunge smoothed estimate below -76 dBm far threshold
        val afterSpike = filter.update(-96)
        assertTrue("Single multipath spike should be damped above -76 dBm, got $afterSpike", afterSpike > -76.0)

        // Sustained walk-away at -86 dBm must smoothly converge below -76 dBm
        var walkAway = afterSpike
        repeat(20) {
            walkAway = filter.update(-86)
        }
        assertTrue("Sustained walk-away should converge below -76 dBm, got $walkAway", walkAway < -76.0)
    }

    @Test
    fun `state machine enforces away grace countdown, cancels on return, locks after grace, and issues unlock challenge on return near`() {
        val policy = ProximityLockPolicy(
            autoLockEnabled = true,
            autoUnlockEnabled = true,
            nearThresholdDbm = -58.0,
            farThresholdDbm = -76.0,
            awayGraceSeconds = 10,
            nearConfirmSeconds = 2,
            unlockCooldownSeconds = 15
        )
        val sm = ProximityLockStateMachine(policy)

        // 1. User present at desk
        val t0 = sm.evaluate(filteredRssiDbm = -52.0, macScreenLocked = false, nowMs = 10_000L)
        assertEquals(ProximityLockState.PRESENT, t0.state)
        assertEquals(ProximityLockAction.NONE, t0.action)

        // 2. Walk away -> enters AWAY_GRACE with 10s countdown
        val t1 = sm.evaluate(filteredRssiDbm = -82.0, macScreenLocked = false, nowMs = 11_000L)
        assertEquals(ProximityLockState.AWAY_GRACE, t1.state)
        assertEquals(ProximityLockAction.NONE, t1.action)
        assertEquals(10, t1.awayCountdownSeconds)

        // 3. After 4s still counting down (6s left)
        val t2 = sm.evaluate(filteredRssiDbm = -84.0, macScreenLocked = false, nowMs = 15_000L)
        assertEquals(ProximityLockState.AWAY_GRACE, t2.state)
        assertEquals(6, t2.awayCountdownSeconds)

        // 4. Walk back in range -> cancels countdown cleanly
        val tCancel = sm.evaluate(filteredRssiDbm = -60.0, macScreenLocked = false, nowMs = 16_000L)
        assertEquals(ProximityLockState.PRESENT, tCancel.state)
        assertEquals(0, tCancel.awayCountdownSeconds)

        // 5. Walk away again and stay away full 10s -> triggers LOCK_MAC
        val tAwayStart = sm.evaluate(filteredRssiDbm = -85.0, macScreenLocked = false, nowMs = 20_000L)
        assertEquals(ProximityLockState.AWAY_GRACE, tAwayStart.state)
        val tLocked = sm.evaluate(filteredRssiDbm = -86.0, macScreenLocked = false, nowMs = 30_000L)
        assertEquals(ProximityLockState.LOCKED_AWAY, tLocked.state)
        assertEquals(ProximityLockAction.LOCK_MAC, tLocked.action)

        // 6. Mac is now locked; user walks back near (-52 dBm) -> waits nearConfirmSeconds (2s)
        val tNearStart = sm.evaluate(filteredRssiDbm = -52.0, macScreenLocked = true, nowMs = 40_000L)
        assertEquals(ProximityLockAction.NONE, tNearStart.action)
        val tUnlockChallenge = sm.evaluate(filteredRssiDbm = -50.0, macScreenLocked = true, nowMs = 42_100L)
        assertEquals(ProximityLockState.UNLOCK_PENDING, tUnlockChallenge.state)
        assertEquals(ProximityLockAction.ISSUE_UNLOCK_CHALLENGE, tUnlockChallenge.action)

        // 7. Immediate re-evaluation within cooldown (15s) does NOT re-issue duplicate challenge
        val tCooldown = sm.evaluate(filteredRssiDbm = -50.0, macScreenLocked = true, nowMs = 45_000L)
        assertEquals(ProximityLockAction.NONE, tCooldown.action)
    }

    @Test
    fun `unlock crypto verifies valid biometric-signed HMAC token and blocks replay, expiry, tampering, and missing biometric`() {
        val fpAndroid = "AA".repeat(32)
        val fpMac = "BB".repeat(32)
        val issuedAt = 1_750_000_000_000L
        val challenge = ProximityUnlockChallengePayload(
            challengeId = "chal-001",
            nonceHex = "0123456789abcdef0123456789abcdef",
            macDeviceId = "mac-studio-1",
            macName = "Mac Studio",
            issuedAtMs = issuedAt,
            expiresAtMs = issuedAt + 30_000L,
            requireBiometric = true
        )

        val validSig = ProximityUnlockCrypto.signChallenge(
            challenge = challenge,
            biometricVerified = true,
            localFingerprint = fpAndroid,
            peerFingerprint = fpMac
        )
        val validResponse = ProximityUnlockResponsePayload(
            challengeId = challenge.challengeId,
            approved = true,
            biometricVerified = true,
            hmacSignatureHex = validSig,
            respondedAtMs = issuedAt + 1_200L
        )

        // Missing biometric when required must fail
        val noBioSig = ProximityUnlockCrypto.signChallenge(challenge, false, fpAndroid, fpMac)
        val noBioResponse = validResponse.copy(biometricVerified = false, hmacSignatureHex = noBioSig)
        val consumed = mutableSetOf<String>()
        assertFalse(ProximityUnlockCrypto.verifyResponse(challenge, noBioResponse, fpMac, fpAndroid, consumed, issuedAt + 1_200L))

        // Tampered signature must fail
        val tampered = validResponse.copy(hmacSignatureHex = "00".repeat(32))
        assertFalse(ProximityUnlockCrypto.verifyResponse(challenge, tampered, fpMac, fpAndroid, consumed, issuedAt + 1_200L))

        // Expired challenge must fail
        assertFalse(ProximityUnlockCrypto.verifyResponse(challenge, validResponse, fpMac, fpAndroid, consumed, issuedAt + 35_000L))

        // Valid response passes once
        assertTrue(ProximityUnlockCrypto.verifyResponse(challenge, validResponse, fpMac, fpAndroid, consumed, issuedAt + 1_500L))
        assertTrue(challenge.challengeId in consumed)

        // Replaying the exact same single-use challengeId must fail
        assertFalse(ProximityUnlockCrypto.verifyResponse(challenge, validResponse, fpMac, fpAndroid, consumed, issuedAt + 1_600L))
    }

    @Test
    fun `version 2_5_0 metadata keeps wire protocol version 2 and round-trips Phase 2 payloads`() {
        assertEquals("2.5.0", WireProtocol.APP_VERSION)
        assertEquals(2, WireProtocol.VERSION)
        assertEquals(2, DroidLinkPorts.PROTOCOL_VERSION)
        assertEquals(47928, DroidLinkPorts.TRACKPAD_UDP_PORT)
        assertEquals(47929, DroidLinkPorts.REVERSE_AUDIO_PORT)

        assertTrue(WireProtocol.Capabilities.WIRELESS_TRACKPAD_V2 in WireProtocol.Capabilities.defaultV2)
        assertTrue(WireProtocol.Capabilities.REVERSE_AUDIO_V2 in WireProtocol.Capabilities.defaultV2)
        assertTrue(WireProtocol.Capabilities.NATIVE_VIRTUAL_MIC_V2 in WireProtocol.Capabilities.defaultV2)
        assertTrue(WireProtocol.Capabilities.BLE_PROXIMITY_AUTOLOCK_V2 in WireProtocol.Capabilities.defaultV2)

        val trackpadJson = ProtocolCodec.encodeEnvelope(
            type = MessageTypes.TRACKPAD_START,
            deviceId = "pixel-9",
            payload = TrackpadStartPayload(udpPort = 47928, sensitivity = 1.5, naturalScroll = false),
            serializer = TrackpadStartPayload.serializer()
        )
        val trackpadEnv = ProtocolCodec.decodeRaw(trackpadJson)
        assertEquals(2, trackpadEnv.v)
        assertEquals(false, ProtocolCodec.decodePayload(trackpadEnv, TrackpadStartPayload.serializer()).naturalScroll)

        val audioJson = ProtocolCodec.encodeEnvelope(
            type = MessageTypes.REVERSE_AUDIO_START,
            deviceId = "pixel-9",
            payload = ReverseAudioStartPayload(sessionId = "s1", targetHost = "192.168.1.42", preferredCodec = "opus"),
            serializer = ReverseAudioStartPayload.serializer()
        )
        val audioEnv = ProtocolCodec.decodeRaw(audioJson)
        assertEquals("opus", ProtocolCodec.decodePayload(audioEnv, ReverseAudioStartPayload.serializer()).preferredCodec)

        val micJson = ProtocolCodec.encodeEnvelope(
            type = MessageTypes.VIRTUAL_MIC_STATUS,
            deviceId = "mac-1",
            payload = VirtualMicStatusPayload(driverInstalled = true, coreAudioRegistered = true, isStreamingAudio = true),
            serializer = VirtualMicStatusPayload.serializer()
        )
        val micPayload = ProtocolCodec.decodePayload(ProtocolCodec.decodeRaw(micJson), VirtualMicStatusPayload.serializer())
        assertEquals("DroidLink Virtual Mic", micPayload.deviceName)
        assertTrue(micPayload.coreAudioRegistered)

        val lockJson = ProtocolCodec.encodeEnvelope(
            type = MessageTypes.PROXIMITY_LOCK_CONFIG,
            deviceId = "mac-1",
            payload = ProximityLockConfigPayload(autoLockEnabled = true, awayGraceSeconds = 12),
            serializer = ProximityLockConfigPayload.serializer()
        )
        val lockPayload = ProtocolCodec.decodePayload(ProtocolCodec.decodeRaw(lockJson), ProximityLockConfigPayload.serializer())
        assertTrue(lockPayload.autoLockEnabled)
        assertEquals(12, lockPayload.awayGraceSeconds)
    }
}
