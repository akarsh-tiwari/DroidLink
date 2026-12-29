package com.droidlink.app

import com.droidlink.app.proximity.DroidLinkBleSpec
import com.droidlink.app.proximity.ProximityRssiFilter
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class BleProximityEngineTest {

    @Test
    fun `rotating encrypted ephemeral BLE payload verifies within +-1 window and rejects tampering`() {
        val fpAndroid = "AA".repeat(32)
        val fpMac = "BB".repeat(32)
        val epoch = 1_750_000_020L

        // Shared proximity key must be symmetric regardless of device order
        assertArrayEquals(
            DroidLinkBleSpec.deriveSharedProximityKey(fpAndroid, fpMac),
            DroidLinkBleSpec.deriveSharedProximityKey(fpMac, fpAndroid)
        )

        val beaconFromAndroid = DroidLinkBleSpec.generateEphemeralPayload(
            localFingerprint = fpAndroid,
            peerFingerprint = fpMac,
            epochSeconds = epoch
        )
        assertEquals(DroidLinkBleSpec.PAYLOAD_LENGTH_BYTES, beaconFromAndroid.size)
        assertEquals(DroidLinkBleSpec.PAYLOAD_VERSION, beaconFromAndroid[0])

        // Mac verifies Android's beacon in same window and ±1 window (900s) skew window ([OPT-1])
        assertEquals(900L, DroidLinkBleSpec.ROTATION_WINDOW_SECONDS)
        assertTrue(DroidLinkBleSpec.verifyEphemeralPayload(beaconFromAndroid, fpMac, fpAndroid, nowEpochSeconds = epoch))
        assertTrue(DroidLinkBleSpec.verifyEphemeralPayload(beaconFromAndroid, fpMac, fpAndroid, nowEpochSeconds = epoch + 890L))
        assertTrue(DroidLinkBleSpec.verifyEphemeralPayload(beaconFromAndroid, fpMac, fpAndroid, nowEpochSeconds = epoch - 890L))

        // Expired window (> 2 windows away) must be rejected
        assertFalse(DroidLinkBleSpec.verifyEphemeralPayload(beaconFromAndroid, fpMac, fpAndroid, nowEpochSeconds = epoch + 2_700L))

        // Unpaired third-party Mac must not verify beacon
        assertFalse(DroidLinkBleSpec.verifyEphemeralPayload(beaconFromAndroid, "CC".repeat(32), fpAndroid, nowEpochSeconds = epoch))

        // Tampering any MAC byte must fail constant-time check
        val tampered = beaconFromAndroid.copyOf()
        tampered[15] = (tampered[15].toInt() xor 0xFF).toByte()
        assertFalse(DroidLinkBleSpec.verifyEphemeralPayload(tampered, fpMac, fpAndroid, nowEpochSeconds = epoch))
    }

    @Test
    fun `ProximityRssiFilter triggers after sustained greater than -52 dBm for 1_5s and holds via hysteresis`() {
        val filter = ProximityRssiFilter()
        val peer = "mac-home"

        // Far away (-74 dBm) -> never triggers
        var snap = filter.onSample(peer, -74, 0L)
        assertFalse(snap.isTriggered)

        // Bring phone next to Mac (-45 dBm) -> EMA rises above -52 dBm after 4 samples, then must sustain 1500ms
        snap = filter.onSample(peer, -46, 200L)
        snap = filter.onSample(peer, -45, 400L)
        snap = filter.onSample(peer, -45, 600L)
        snap = filter.onSample(peer, -45, 900L)
        assertTrue("Smoothed RSSI should now exceed -52 dBm (was ${snap.smoothedRssi})", snap.smoothedRssi > -52.0)
        assertFalse("Must not trigger before 1.5s sustain", snap.isTriggered)

        snap = filter.onSample(peer, -45, 1_800L)
        assertFalse(snap.isTriggered)

        snap = filter.onSample(peer, -44, 2_500L)
        assertTrue("Should trigger after >= 1.5s sustained above -52 dBm", snap.isTriggered)

        // Hysteresis band (-57 dBm is between -62 and -52): overlay MUST stay active without flickering
        snap = filter.onSample(peer, -57, 3_000L)
        snap = filter.onSample(peer, -57, 4_000L)
        snap = filter.onSample(peer, -57, 5_500L)
        assertTrue("Hysteresis should keep trigger active above -62 dBm", snap.isTriggered)

        // Move phone far away (-72 dBm) -> releases after 2.0s below -62 dBm
        snap = filter.onSample(peer, -72, 6_000L)
        snap = filter.onSample(peer, -75, 7_000L)
        assertTrue("Should wait 2.0s release sustain before hiding", snap.isTriggered)
        snap = filter.onSample(peer, -75, 9_500L)
        assertFalse("Should release after >= 2.0s below -62 dBm", snap.isTriggered)
    }

    @Test
    fun `ProximityRssiFilter enforces dismiss cooldown and stale peer pruning`() {
        val filter = ProximityRssiFilter()
        val peer = "mac-office"

        // Trigger immediately with strong RSSI
        filter.onSample(peer, -42, 0L)
        val triggered = filter.onSample(peer, -42, 1_600L)
        assertTrue(triggered.isTriggered)

        // User dismisses overlay -> cooldown suppresses immediate re-trigger for 8s
        filter.dismiss(peer, nowMs = 2_000L)
        val duringCooldown = filter.onSample(peer, -40, 5_000L)
        assertFalse(duringCooldown.isTriggered)

        // After cooldown expires (10_000ms+), sustained proximity triggers again
        filter.onSample(peer, -40, 10_500L)
        val afterCooldown = filter.onSample(peer, -40, 12_200L)
        assertTrue(afterCooldown.isTriggered)

        // Silence beyond stale timeout (3.5s) expires peer cleanly
        val expired = filter.pruneStale(nowMs = 16_000L)
        assertEquals(listOf(peer), expired)
    }
}
