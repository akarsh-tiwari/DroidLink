package com.droidlink.app

import com.macconnect.app.network.PeerSessionManager
import com.macconnect.app.network.PendingMacPairingPrompt
import com.macconnect.app.protocol.ClipboardUpdatePayload
import com.macconnect.app.protocol.WireProtocol
import com.macconnect.app.security.IdentityStore
import com.macconnect.app.security.TrustedMacDevice
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.nio.charset.StandardCharsets
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference

class MultiHostPairingTest {

    @Test
    fun `IdentityStore manages multiple Mac profiles with pinned certs, labels, mDNS hostnames, and priority ordering`() {
        val store = IdentityStore.createEphemeralForTest("Pixel-MultiHost")
        val now = System.currentTimeMillis()

        val homeMac = TrustedMacDevice(
            deviceId = "mac-home",
            name = "MacBook Pro",
            model = "Mac16,1",
            certFingerprint = "11".repeat(32),
            lastKnownIp = "192.168.1.20",
            controlPort = 47921,
            transferPort = 47922,
            pairedAtMs = now,
            lastSeenAtMs = now,
            friendlyLabel = "Home Mac",
            mdnsHostname = "home-mbp.local",
            connectionPriority = 20
        )
        val officeMac = TrustedMacDevice(
            deviceId = "mac-office",
            name = "Mac Studio",
            model = "Mac14,14",
            certFingerprint = "22".repeat(32),
            lastKnownIp = "10.0.4.18",
            controlPort = 47921,
            transferPort = 47922,
            pairedAtMs = now,
            lastSeenAtMs = now,
            friendlyLabel = "Office Mac",
            mdnsHostname = "office-studio.local",
            connectionPriority = 5
        )

        store.saveTrustedDevice(homeMac)
        store.saveTrustedDevice(officeMac)

        // Office Mac has lower priority integer (5 < 20), so it must sort first
        val sorted = store.loadTrustedDevices()
        assertEquals(2, sorted.size)
        assertEquals("Office Mac", sorted[0].displayLabel)
        assertEquals("Home Mac", sorted[1].displayLabel)
        assertEquals("office-studio.local", sorted[0].mdnsHostname)

        // Promote Home Mac to priority 1 via updateHostProfile
        val updated = store.updateHostProfile(
            deviceId = "mac-home",
            friendlyLabel = "Home MacBook Pro",
            mdnsHostname = "alex-home.local",
            connectionPriority = 1
        )
        assertNotNull(updated)
        val resorted = store.loadTrustedDevices()
        assertEquals("mac-home", resorted[0].deviceId)
        assertEquals("Home MacBook Pro", resorted[0].displayLabel)
        assertEquals("alex-home.local", resorted[0].mdnsHostname)
        // Both distinct certificates must remain independently pinned
        assertNotNull(store.isTrusted("11".repeat(32)))
        assertNotNull(store.isTrusted("22".repeat(32)))
    }

    @Test
    fun `PeerSessionManager connects 1 Android simultaneously to Home Mac and Office Mac and fast-switches without re-pairing`() {
        val homeMacId = IdentityStore.createEphemeralForTest("Home-Mac")
        val officeMacId = IdentityStore.createEphemeralForTest("Office-Mac")
        val phoneId = IdentityStore.createEphemeralForTest("Android-Phone")

        val homeServer = PeerSessionManager(homeMacId, "Home Mac", "Mac16,1", "15.2", preferredControlPort = 0)
        val officeServer = PeerSessionManager(officeMacId, "Office Mac", "Mac14,14", "15.2", preferredControlPort = 0)
        val phoneClient = PeerSessionManager(phoneId, "Pixel 9 Pro", "Pixel 9 Pro", "15", preferredControlPort = 0)

        val homeClipLatch = CountDownLatch(1)
        val officeClipLatch = CountDownLatch(1)
        val homeClipText = AtomicReference<String>()
        val officeClipText = AtomicReference<String>()

        try {
            val homePaired = CountDownLatch(2)
            homeServer.events = object : PeerSessionManager.Events {
                override fun onPairingApprovalNeeded(prompt: PendingMacPairingPrompt) {
                    homeServer.respondToPairingPrompt(prompt.promptId, accept = true)
                }
                override fun onMacConnected(mac: TrustedMacDevice, isUsb: Boolean, peerHost: String) {
                    homePaired.countDown()
                }
                override fun onClipboardReceived(payload: ClipboardUpdatePayload) {
                    homeClipText.set(payload.textContent)
                    homeClipLatch.countDown()
                }
            }
            phoneClient.events = object : PeerSessionManager.Events {
                override fun onMacConnected(mac: TrustedMacDevice, isUsb: Boolean, peerHost: String) {
                    homePaired.countDown()
                }
            }

            homeServer.start()
            officeServer.start()
            phoneClient.start()

            // Pair & connect Home Mac first
            phoneClient.dialMac(
                host = "127.0.0.1",
                port = homeServer.listeningPort,
                expectedFingerprint = homeMacId.certificateFingerprint,
                qrToken = null,
                initiatePairing = true
            )
            assertTrue("Home Mac pairing failed", homePaired.await(8, TimeUnit.SECONDS))

            // Pair & connect Office Mac simultaneously (keeping Home Mac session alive!)
            val officePaired = CountDownLatch(2)
            officeServer.events = object : PeerSessionManager.Events {
                override fun onPairingApprovalNeeded(prompt: PendingMacPairingPrompt) {
                    officeServer.respondToPairingPrompt(prompt.promptId, accept = true)
                }
                override fun onMacConnected(mac: TrustedMacDevice, isUsb: Boolean, peerHost: String) {
                    officePaired.countDown()
                }
                override fun onClipboardReceived(payload: ClipboardUpdatePayload) {
                    officeClipText.set(payload.textContent)
                    officeClipLatch.countDown()
                }
            }
            phoneClient.events = object : PeerSessionManager.Events {
                override fun onMacConnected(mac: TrustedMacDevice, isUsb: Boolean, peerHost: String) {
                    officePaired.countDown()
                }
            }

            phoneClient.dialMac(
                host = "127.0.0.1",
                port = officeServer.listeningPort,
                expectedFingerprint = officeMacId.certificateFingerprint,
                qrToken = null,
                initiatePairing = true
            )
            assertTrue("Office Mac pairing failed", officePaired.await(8, TimeUnit.SECONDS))

            // Both Macs must be simultaneously connected in the session pool
            val connectedIds = phoneClient.connectedMacs.map { it.deviceId }.toSet()
            assertEquals(setOf(homeMacId.localDeviceId, officeMacId.localDeviceId), connectedIds)

            // Active Mac is Office Mac -> send clipboard -> reaches Office Mac
            val msgOffice = "Clipboard for Office Mac"
            assertTrue(
                phoneClient.sendEncryptedClipboard(
                    ClipboardUpdatePayload("c-off", "text/plain", WireProtocol.sha256Hex(msgOffice.toByteArray(StandardCharsets.UTF_8)), msgOffice, null)
                )
            )
            assertTrue("Office Mac did not receive clipboard", officeClipLatch.await(5, TimeUnit.SECONDS))
            assertEquals(msgOffice, officeClipText.get())

            // Fast-switch to Home Mac without re-pairing -> send clipboard -> reaches Home Mac
            assertTrue(phoneClient.switchActiveMac(homeMacId.localDeviceId))
            assertEquals(homeMacId.localDeviceId, phoneClient.activeMac?.deviceId)
            val msgHome = "Clipboard for Home Mac"
            assertTrue(
                phoneClient.sendEncryptedClipboard(
                    ClipboardUpdatePayload("c-home", "text/plain", WireProtocol.sha256Hex(msgHome.toByteArray(StandardCharsets.UTF_8)), msgHome, null)
                )
            )
            assertTrue("Home Mac did not receive clipboard after quick-switch", homeClipLatch.await(5, TimeUnit.SECONDS))
            assertEquals(msgHome, homeClipText.get())
        } finally {
            phoneClient.stop()
            homeServer.stop()
            officeServer.stop()
        }
    }
}
