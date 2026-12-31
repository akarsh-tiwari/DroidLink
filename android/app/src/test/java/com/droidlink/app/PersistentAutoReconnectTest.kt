package com.droidlink.app

import com.macconnect.app.network.PeerSessionManager
import com.macconnect.app.network.PendingMacPairingPrompt
import com.macconnect.app.protocol.WireProtocol
import com.macconnect.app.security.IdentityStore
import com.macconnect.app.security.TrustedMacDevice
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference

class PersistentAutoReconnectTest {

    @Test
    fun `disconnect and transient dial failure preserve pinned trust and auto-reconnect without QR rescan`() {
        val macIdentity = IdentityStore.createEphemeralForTest("Mac-AutoReconnect")
        val phoneIdentity = IdentityStore.createEphemeralForTest("Pixel-AutoReconnect")

        val macSession = PeerSessionManager(macIdentity, "MacBook Pro", "Mac16,1", "15.0", preferredControlPort = 0)
        val phoneSession = PeerSessionManager(phoneIdentity, "Pixel 9", "Pixel", "15", preferredControlPort = 0)

        val pairedLatch = CountDownLatch(2)
        val disconnectLatch = CountDownLatch(1)
        val reconnectedLatch = CountDownLatch(2)
        val trustResetEvents = AtomicInteger(0)
        val connectCount = AtomicInteger(0)

        macSession.events = object : PeerSessionManager.Events {
            override fun onPairingApprovalNeeded(prompt: PendingMacPairingPrompt) {
                macSession.respondToPairingPrompt(prompt.promptId, accept = true)
            }

            override fun onMacConnected(mac: TrustedMacDevice, isUsb: Boolean, peerHost: String) {
                if (pairedLatch.count > 0) pairedLatch.countDown() else reconnectedLatch.countDown()
            }
        }

        phoneSession.events = object : PeerSessionManager.Events {
            override fun onMacConnected(mac: TrustedMacDevice, isUsb: Boolean, peerHost: String) {
                if (connectCount.incrementAndGet() == 1) {
                    pairedLatch.countDown()
                } else {
                    reconnectedLatch.countDown()
                }
            }

            override fun onMacDisconnected() {
                disconnectLatch.countDown()
            }

            override fun onTrustResetRequired(reason: String) {
                trustResetEvents.incrementAndGet()
            }
        }

        try {
            macSession.start()
            phoneSession.start()
            val macPort = macSession.listeningPort
            assertTrue(macPort > 0)

            // 1. Initial pairing handshake
            phoneSession.dialMac(
                host = "127.0.0.1",
                port = macPort,
                expectedFingerprint = macIdentity.certificateFingerprint,
                qrToken = null,
                initiatePairing = true,
                userInitiated = true
            )
            assertTrue("Initial pairing should complete", pairedLatch.await(8, TimeUnit.SECONDS))
            val savedMac = phoneIdentity.findTrustedById(macIdentity.localDeviceId)
            assertNotNull("Paired Mac must be persisted in IdentityStore", savedMac)
            assertNotNull("Peer X.509 certDERBase64 must be persisted", savedMac!!.certDERBase64)
            val persistedPem = IdentityStore.pemString(savedMac.certDERBase64!!)
            assertTrue(persistedPem.startsWith("-----BEGIN CERTIFICATE-----"))

            // 2. Simulate transient disconnect + failed dial to an unreachable port
            phoneSession.disconnectActive()
            assertTrue("Disconnect event should fire", disconnectLatch.await(5, TimeUnit.SECONDS))

            phoneSession.dialMac(
                host = "127.0.0.1",
                port = 1,
                expectedFingerprint = savedMac.certFingerprint,
                qrToken = null,
                initiatePairing = false,
                userInitiated = false
            )
            // Pinned trust must NEVER be cleared on transient disconnect or failed dial
            assertNotNull(phoneIdentity.isTrusted(macIdentity.certificateFingerprint))
            assertEquals(0, trustResetEvents.get())

            // 3. Automatic reconnect via persisted trusted device without scanning QR again
            val reconnectTarget = savedMac.copy(lastKnownIp = "127.0.0.1", controlPort = macPort)
            phoneSession.tryReconnectTrustedMac(reconnectTarget, userInitiated = false)
            assertTrue("Should auto-reconnect without QR rescan", reconnectedLatch.await(8, TimeUnit.SECONDS))
            assertTrue(phoneSession.isConnected)
            assertEquals(0, trustResetEvents.get())

            // CertDERBase64 must still be preserved after reconnect
            val afterReconnect = phoneIdentity.findTrustedById(macIdentity.localDeviceId)
            assertEquals(savedMac.certDERBase64, afterReconnect?.certDERBase64)
        } finally {
            phoneSession.stop()
            macSession.stop()
        }
    }

    @Test
    fun `explicit pair_revoke clears pinned trust and triggers trust reset signal`() {
        val macIdentity = IdentityStore.createEphemeralForTest("Mac-Revoke")
        val phoneIdentity = IdentityStore.createEphemeralForTest("Pixel-Revoke")

        val macSession = PeerSessionManager(macIdentity, "MacBook", "Mac16,1", "15.0", preferredControlPort = 0)
        val phoneSession = PeerSessionManager(phoneIdentity, "Pixel 9", "Pixel", "15", preferredControlPort = 0)

        val pairedLatch = CountDownLatch(2)
        val trustResetLatch = CountDownLatch(1)
        val trustResetReason = AtomicReference<String?>(null)

        macSession.events = object : PeerSessionManager.Events {
            override fun onPairingApprovalNeeded(prompt: PendingMacPairingPrompt) {
                macSession.respondToPairingPrompt(prompt.promptId, accept = true)
            }

            override fun onMacConnected(mac: TrustedMacDevice, isUsb: Boolean, peerHost: String) {
                pairedLatch.countDown()
            }
        }
        phoneSession.events = object : PeerSessionManager.Events {
            override fun onMacConnected(mac: TrustedMacDevice, isUsb: Boolean, peerHost: String) {
                pairedLatch.countDown()
            }

            override fun onTrustResetRequired(reason: String) {
                trustResetReason.set(reason)
                trustResetLatch.countDown()
            }
        }

        try {
            macSession.start()
            phoneSession.start()

            phoneSession.dialMac(
                host = "127.0.0.1",
                port = macSession.listeningPort,
                expectedFingerprint = macIdentity.certificateFingerprint,
                qrToken = null,
                initiatePairing = true,
                userInitiated = true
            )
            assertTrue(pairedLatch.await(8, TimeUnit.SECONDS))
            assertNotNull(phoneIdentity.isTrusted(macIdentity.certificateFingerprint))

            // Explicit revoke from Mac must send pair_revoke and clear Android trust
            macSession.revokeAndDisconnect(phoneIdentity.localDeviceId, notifyPeer = true)
            assertTrue("Android must receive trust reset on explicit pair_revoke", trustResetLatch.await(5, TimeUnit.SECONDS))
            assertTrue(trustResetReason.get().orEmpty().contains("Trust Reset"))
            assertNull("Explicit pair_revoke must clear pinned peer trust", phoneIdentity.isTrusted(macIdentity.certificateFingerprint))
        } finally {
            phoneSession.stop()
            macSession.stop()
        }
    }

    @Test
    fun `IdentityStore preserves lastKnownIp and certDERBase64 when reconnecting over USB`() {
        val store = IdentityStore.createEphemeralForTest("Pixel-UsbPreserve")
        val now = System.currentTimeMillis()
        val fp = "AA".repeat(32)
        val derB64 = "MIIB" // placeholder valid base64 bytes

        store.saveTrustedDevice(
            TrustedMacDevice(
                deviceId = "mac-1",
                name = "MacBook Pro",
                model = "Mac16,1",
                certFingerprint = fp,
                lastKnownIp = "192.168.1.42",
                controlPort = WireProtocol.DEFAULT_CONTROL_PORT,
                transferPort = WireProtocol.DEFAULT_TRANSFER_PORT,
                pairedAtMs = now,
                lastSeenAtMs = now,
                certDERBase64 = derB64
            )
        )

        // Simulate USB reconnect save where lastKnownIp is null/loopback and certDERBase64 is omitted
        store.saveTrustedDevice(
            TrustedMacDevice(
                deviceId = "mac-1",
                name = "MacBook Pro",
                model = "Mac16,1",
                certFingerprint = fp,
                lastKnownIp = "127.0.0.1",
                controlPort = WireProtocol.DEFAULT_CONTROL_PORT,
                transferPort = WireProtocol.DEFAULT_TRANSFER_PORT,
                pairedAtMs = now,
                lastSeenAtMs = now + 5_000L,
                certDERBase64 = null
            )
        )

        val stored = store.findTrustedById("mac-1")
        assertNotNull(stored)
        assertEquals("192.168.1.42", stored?.lastKnownIp)
        assertEquals(derB64, stored?.certDERBase64)
        assertFalse(stored?.certFingerprint.isNullOrEmpty())
    }
}
