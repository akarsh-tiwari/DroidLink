package com.macconnect.app

import com.macconnect.app.network.PeerSessionManager
import com.macconnect.app.network.PendingMacPairingPrompt
import com.macconnect.app.protocol.*
import com.macconnect.app.security.IdentityStore
import com.macconnect.app.security.RuntimeIntegrityGuard
import com.macconnect.app.security.SessionCipher
import com.macconnect.app.security.TrustedMacDevice
import com.macconnect.app.security.VaultStrings
import com.macconnect.app.transfer.TransferCoordinator
import com.macconnect.app.transfer.TransferJob
import org.junit.Assert.*
import org.junit.Test
import java.io.File
import java.nio.charset.StandardCharsets
import java.nio.file.Files
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference

class MacConnectIntegrationTest {

    @Test
    fun `SAS 6-digit PIN and QR HMAC proof are deterministic and symmetric`() {
        val fpMac = "A1".repeat(32)
        val fpAndroid = "B2".repeat(32)

        val sas1 = WireProtocol.sasCode(fpMac, fpAndroid)
        val sas2 = WireProtocol.sasCode(fpAndroid, fpMac)
        assertEquals(sas1, sas2)
        assertEquals(6, sas1.length)
        assertTrue(sas1.all { it.isDigit() })

        val token = "OneTimeQrToken2026AbCdEf"
        val proof = WireProtocol.qrPairingProof(token, fpAndroid, fpMac)
        assertTrue(InputGuard.isValidSha256Hex(proof))
        assertNotEquals(proof, WireProtocol.qrPairingProof("WrongToken123456", fpAndroid, fpMac))
    }

    @Test
    fun `Pairing URI accepts LAN, Wi-Fi Direct, and link-local P2P while blocking public IPs`() {
        val fp = "9C".repeat(32)
        val lanUri = PairingUri(
            deviceId = "macbook-pro-m4",
            deviceName = "Alex's MacBook Pro",
            ip = "192.168.1.42",
            controlPort = 47921,
            transferPort = 47922,
            certFingerprint = fp,
            token = "TokenAbcDef234567"
        )
        assertEquals(lanUri, PairingUri.parse(lanUri.toUriString()))

        // v1.2.1 Ultra-compact 16-char fingerprint prefix QR URI (< 100 chars for <300ms camera lock)
        val compactUri = PairingUri(
            deviceId = "a1b2c3d4",
            deviceName = "MacBook",
            ip = "192.168.1.42",
            controlPort = 47921,
            transferPort = 47922,
            certFingerprint = "9C9C9C9C9C9C9C9C",
            token = "TokenAbcDef23456"
        )
        assertTrue("Compact QR URI should be < 105 chars, got ${compactUri.toUriString().length}", compactUri.toUriString().length < 105)
        assertEquals(compactUri, PairingUri.parse(compactUri.toUriString()))

        // Wi-Fi Direct (192.168.49.1), Link-Local P2P (169.254.22.10), and canonical legacy v1 droidlink://pair must succeed
        assertNotNull(PairingUri.parse("droidlink://pair?v=1&id=mac1&name=Mac&ip=192.168.49.1&port=47921&xfer=47922&fp=$fp&token=TokenAbcDef234567"))
        assertNotNull(PairingUri.parse("droidlink://pair?v=1&id=mac1&name=Mac&ip=169.254.22.10&port=47921&xfer=47922&fp=$fp&token=TokenAbcDef234567"))
        assertNotNull(PairingUri.parse("macconnect://pair?v=2&id=mac1&name=Mac&ip=192.168.1.42&port=47921&xfer=47922&fp=$fp&token=TokenAbcDef234567"))

        // IPv6 link-local (fe80::) must be accepted for Bonjour connections
        assertTrue(InputGuard.isAllowedPeerAddress("fe80::1c2b:3eff:fe4d:5a6b%wlan0"))
        assertFalse(InputGuard.isAllowedPeerAddress("2001:4860:4860::8888"))

        // Public IP, privileged port, unknown scheme, or <16-char fingerprint must fail
        assertNull(PairingUri.parse("droidlink://pair?v=1&id=mac1&name=Mac&ip=8.8.8.8&port=47921&xfer=47922&fp=$fp&token=TokenAbcDef234567"))
        assertNull(PairingUri.parse("https://pair?v=1&id=mac1&name=Mac&ip=192.168.1.42&port=47921&xfer=47922&fp=$fp&token=TokenAbcDef234567"))
        assertNull(PairingUri.parse("droidlink://pair?v=1&id=mac1&name=Mac&ip=192.168.1.42&port=80&xfer=47922&fp=$fp&token=TokenAbcDef234567"))
        assertNull(PairingUri.parse("droidlink://pair?d=mac1&n=Mac&i=192.168.1.42&f=ABCD1234&t=TokenAbcDef234567"))
    }

    @Test
    fun `VaultStrings rolling XOR unpack and RuntimeIntegrityGuard probes validate cleanly`() {
        assertEquals("AndroidKeyStore", VaultStrings.keystoreProvider)
        assertEquals("MacConnect-E2EE-AES256GCM-v2", VaultStrings.hkdfDomainInfo)
        assertEquals(64, VaultStrings.releaseSignerDigest.length)

        val tempDir = Files.createTempDirectory("mc-guard-test").toFile()
        try {
            val cleanStatus = File(tempDir, "status_clean").apply { writeText("Name:\tcom.macconnect.app\nTracerPid:\t0\n") }
            val tracedStatus = File(tempDir, "status_traced").apply { writeText("Name:\tcom.macconnect.app\nTracerPid:\t4129\n") }
            assertFalse(RuntimeIntegrityGuard.isPtraceAttached(cleanStatus))
            assertTrue(RuntimeIntegrityGuard.isPtraceAttached(tracedStatus))

            val cleanMaps = File(tempDir, "maps_clean").apply { writeText("7f0000-7f1000 r-xp /system/lib64/libc.so\n") }
            val hookedMaps = File(tempDir, "maps_frida").apply { writeText("7f0000-7f1000 r-xp /data/local/tmp/frida-agent-64.so\n") }
            assertFalse(RuntimeIntegrityGuard.hasHookingArtifacts(cleanMaps))
            assertTrue(RuntimeIntegrityGuard.hasHookingArtifacts(hookedMaps))
        } finally {
            tempDir.deleteRecursively()
        }
    }

    @Test
    fun `X25519 ECDH plus HKDF-SHA256 plus AES-256-GCM SessionCipher encrypts and rejects tampering`() {
        val fpMac = "AA".repeat(32)
        val fpAndroid = "BB".repeat(32)

        val macHandshake = SessionCipher.EphemeralHandshake()
        val androidHandshake = SessionCipher.EphemeralHandshake()

        assertNotNull(macHandshake.publicKeyBase64)
        assertNotNull(androidHandshake.publicKeyBase64)

        val macCipher = macHandshake.derivePeerCipher(androidHandshake.publicKeyBase64, fpMac, fpAndroid)
        val androidCipher = androidHandshake.derivePeerCipher(macHandshake.publicKeyBase64, fpAndroid, fpMac)
        assertNotNull(macCipher)
        assertNotNull(androidCipher)

        val secretClipboard = "sk-live-secret-clipboard-token-998877"
        val sealed = androidCipher!!.sealUtf8Base64(secretClipboard)
        assertFalse(sealed.contains("secret"))
        assertEquals(secretClipboard, macCipher!!.openUtf8Base64(sealed))

        // Flip 1 bit in ciphertext -> AES-256-GCM authentication tag must reject immediately
        val raw = java.util.Base64.getDecoder().decode(sealed)
        raw[raw.size - 5] = (raw[raw.size - 5].toInt() xor 0x01).toByte()
        assertNull(macCipher.open(raw))
    }

    @Test
    fun `End-to-end TLS 1_3 mutual auth pairing, E2EE clipboard sync, auto-trust reconnect, and revocation`() {
        val serverIdentity = IdentityStore.createEphemeralForTest("MacBook-M4")
        val clientIdentity = IdentityStore.createEphemeralForTest("Android-Device")

        val serverConnected = CountDownLatch(1)
        val clientConnected = CountDownLatch(1)
        val clipboardLatch = CountDownLatch(1)
        val receivedClip = AtomicReference<ClipboardUpdatePayload>()

        val serverSession = PeerSessionManager(
            identityStore = serverIdentity,
            deviceDisplayName = "MacBook Pro M4",
            deviceModelName = "Mac16,1",
            osVersionName = "15.2",
            preferredControlPort = 0
        )
        val clientSession = PeerSessionManager(
            identityStore = clientIdentity,
            deviceDisplayName = "Pixel 9 Pro",
            deviceModelName = "Pixel 9",
            osVersionName = "15",
            preferredControlPort = 0
        )

        try {
            serverSession.events = object : PeerSessionManager.Events {
                override fun onPairingApprovalNeeded(prompt: PendingMacPairingPrompt) {
                    serverSession.respondToPairingPrompt(prompt.promptId, accept = true)
                }
                override fun onMacConnected(mac: TrustedMacDevice, isUsb: Boolean, peerHost: String) {
                    serverConnected.countDown()
                }
                override fun onClipboardReceived(payload: ClipboardUpdatePayload) {
                    receivedClip.set(payload)
                    clipboardLatch.countDown()
                }
            }
            clientSession.events = object : PeerSessionManager.Events {
                override fun onMacConnected(mac: TrustedMacDevice, isUsb: Boolean, peerHost: String) {
                    clientConnected.countDown()
                }
            }

            serverSession.start()
            clientSession.start()

            clientSession.dialMac(
                host = "127.0.0.1",
                port = serverSession.listeningPort,
                expectedFingerprint = serverIdentity.certificateFingerprint,
                qrToken = null,
                initiatePairing = true
            )

            assertTrue("Server failed pairing", serverConnected.await(8, TimeUnit.SECONDS))
            assertTrue("Client failed pairing", clientConnected.await(8, TimeUnit.SECONDS))
            assertTrue("E2EE X25519 session cipher not negotiated on client", clientSession.hasE2eeSessionKey)
            assertTrue("E2EE X25519 session cipher not negotiated on server", serverSession.hasE2eeSessionKey)

            val clipText = "Encrypted clipboard over X25519 + AES-256-GCM"
            val clipHash = WireProtocol.sha256Hex(clipText.toByteArray(StandardCharsets.UTF_8))
            assertTrue(
                clientSession.sendEncryptedClipboard(
                    ClipboardUpdatePayload("c1", "text/plain", clipHash, clipText, null)
                )
            )
            assertTrue("E2EE clipboard did not arrive", clipboardLatch.await(5, TimeUnit.SECONDS))
            assertEquals(clipText, receivedClip.get()?.textContent)

            // Disconnect and verify zero-prompt auto-trust reconnect
            clientSession.disconnectActive()
            Thread.sleep(150)
            val reconnectLatch = CountDownLatch(1)
            clientSession.events = object : PeerSessionManager.Events {
                override fun onMacConnected(mac: TrustedMacDevice, isUsb: Boolean, peerHost: String) {
                    reconnectLatch.countDown()
                }
            }
            clientSession.dialMac(
                host = "127.0.0.1",
                port = serverSession.listeningPort,
                expectedFingerprint = serverIdentity.certificateFingerprint,
                qrToken = null,
                initiatePairing = false
            )
            assertTrue("Auto-trust reconnect failed", reconnectLatch.await(6, TimeUnit.SECONDS))

            clientSession.revokeAndDisconnect(serverIdentity.localDeviceId)
            assertTrue(clientIdentity.loadTrustedDevices().isEmpty())
        } finally {
            clientSession.stop()
            serverSession.stop()
        }
    }

    @Test
    fun `Clean re-pairing overwrites stale certificate and recovers via HELLO_UNTRUSTED after peer trust reset`() {
        val serverIdentity = IdentityStore.createEphemeralForTest("MacBook-RePair")
        val clientIdentity = IdentityStore.createEphemeralForTest("Moto-G82-5G")

        // Verify IdentityStore overwrites old pinned cert when same deviceId re-pairs with a new keypair
        val staleFp = "11".repeat(32)
        clientIdentity.saveTrustedDevice(
            TrustedMacDevice(serverIdentity.localDeviceId, "MacBook", "Mac16,1", staleFp, "127.0.0.1", 47921, 47922, 1L, 1L)
        )
        assertNotNull(clientIdentity.isTrusted(staleFp))

        val serverSession = PeerSessionManager(
            identityStore = serverIdentity,
            deviceDisplayName = "MacBook",
            deviceModelName = "Mac16,1",
            osVersionName = "15.2",
            preferredControlPort = 0
        )
        val clientSession = PeerSessionManager(
            identityStore = clientIdentity,
            deviceDisplayName = "Motorola G82 5G",
            deviceModelName = "moto g82 5G",
            osVersionName = "14",
            preferredControlPort = 0
        )

        try {
            val pair1Done = CountDownLatch(2)
            serverSession.events = object : PeerSessionManager.Events {
                override fun onPairingApprovalNeeded(prompt: PendingMacPairingPrompt) {
                    serverSession.respondToPairingPrompt(prompt.promptId, accept = true)
                }
                override fun onMacConnected(mac: TrustedMacDevice, isUsb: Boolean, peerHost: String) {
                    pair1Done.countDown()
                }
            }
            clientSession.events = object : PeerSessionManager.Events {
                override fun onMacConnected(mac: TrustedMacDevice, isUsb: Boolean, peerHost: String) {
                    pair1Done.countDown()
                }
            }

            serverSession.start()
            clientSession.start()

            // Re-pair using compact 16-char fingerprint prefix -> must overwrite staleFp!
            val compactPrefix = serverIdentity.certificateFingerprint.take(16)
            clientSession.pairViaQrUri(
                PairingUri(
                    deviceId = serverIdentity.localDeviceId.take(8),
                    deviceName = "MacBook",
                    ip = "127.0.0.1",
                    controlPort = serverSession.listeningPort,
                    transferPort = 47922,
                    certFingerprint = compactPrefix,
                    token = "FreshQrToken1234"
                )
            )
            assertTrue("Compact prefix re-pairing failed", pair1Done.await(8, TimeUnit.SECONDS))
            assertNull("Stale certificate should have been overwritten", clientIdentity.isTrusted(staleFp))
            assertNotNull("New certificate should be pinned", clientIdentity.isTrusted(serverIdentity.certificateFingerprint))
            assertEquals(1, clientIdentity.loadTrustedDevices().size)

            // Now simulate Mac clicking "Reset & Re-Pair" (wiping Mac's trust store while Phone still trusts Mac!)
            clientSession.disconnectActive()
            serverSession.resetAllTrustAndRestart()
            assertTrue(serverIdentity.loadTrustedDevices().isEmpty())

            // Phone user taps Reconnect (userInitiated = true) -> Mac replies HELLO_UNTRUSTED -> Phone auto-escalates to PAIR_REQUEST!
            val recoverLatch = CountDownLatch(2)
            serverSession.events = object : PeerSessionManager.Events {
                override fun onPairingApprovalNeeded(prompt: PendingMacPairingPrompt) {
                    serverSession.respondToPairingPrompt(prompt.promptId, accept = true)
                }
                override fun onMacConnected(mac: TrustedMacDevice, isUsb: Boolean, peerHost: String) {
                    recoverLatch.countDown()
                }
            }
            clientSession.events = object : PeerSessionManager.Events {
                override fun onMacConnected(mac: TrustedMacDevice, isUsb: Boolean, peerHost: String) {
                    recoverLatch.countDown()
                }
            }

            clientSession.dialMac(
                host = "127.0.0.1",
                port = serverSession.listeningPort,
                expectedFingerprint = null,
                qrToken = null,
                initiatePairing = false,
                userInitiated = true
            )
            assertTrue("HELLO_UNTRUSTED automatic re-pair escalation failed", recoverLatch.await(8, TimeUnit.SECONDS))
        } finally {
            clientSession.stop()
            serverSession.stop()
        }
    }

    @Test
    fun `Multi-threaded TLS 1_3 transfer supports folder preservation, non-overwrite, and mid-file byte-offset resume`() {
        val senderId = IdentityStore.createEphemeralForTest("SenderPeer")
        val receiverId = IdentityStore.createEphemeralForTest("ReceiverPeer")

        val tempRoot = Files.createTempDirectory("macconnect-xfer-test").toFile()
        val srcDir = File(tempRoot, "src").apply { mkdirs() }
        val dstDir = File(tempRoot, "Downloads/Mac-connect").apply { mkdirs() }

        val existingProtected = File(dstDir, "notes.txt")
        val protectedBytes = "KEEP_EXISTING_FILE".toByteArray(StandardCharsets.UTF_8)
        existingProtected.writeBytes(protectedBytes)

        val collidingFile = File(srcDir, "notes.txt").apply {
            writeBytes("Incoming Mac-connect notes v2".toByteArray(StandardCharsets.UTF_8))
        }

        // Create a subfolder file and a 600 KB binary video with pre-existing 256 KB .part file to verify RESUME_OFFSET!
        val subFolder = File(srcDir, "VacationClips").apply { mkdirs() }
        val videoBytes = ByteArray(600 * 1024).also { SecureRandom().nextBytes(it) }
        val videoFile = File(subFolder, "clip_4k.mp4").apply { writeBytes(videoBytes) }
        val videoSha = MessageDigest.getInstance("SHA-256").digest(videoBytes).joinToString("") { "%02X".format(it) }

        // Pre-seed a valid 256 KB partial file in destination subfolder to prove byte-offset resume!
        val dstSubFolder = File(dstDir, "VacationClips").apply { mkdirs() }
        val partFile = File(dstSubFolder, ".macconnect-${videoSha.take(32).lowercase()}.part")
        partFile.writeBytes(videoBytes.copyOfRange(0, 256 * 1024))

        val now = System.currentTimeMillis()
        senderId.saveTrustedDevice(
            TrustedMacDevice(receiverId.localDeviceId, "Mac", "Mac16,1", receiverId.certificateFingerprint, "127.0.0.1", 47921, 47922, now, now)
        )
        receiverId.saveTrustedDevice(
            TrustedMacDevice(senderId.localDeviceId, "Android", "Pixel", senderId.certificateFingerprint, "127.0.0.1", 47921, 47922, now, now)
        )

        val senderXfer = TransferCoordinator(senderId, { srcDir }, preferredPort = 0)
        val receiverXfer = TransferCoordinator(receiverId, { dstDir }, preferredPort = 0)

        val senderDone = CountDownLatch(1)
        val receiverDone = CountDownLatch(1)

        try {
            senderXfer.startServer()
            receiverXfer.startServer()

            senderXfer.sendOffer = { offer -> receiverXfer.handleInboundOffer(offer) }
            receiverXfer.sendDecision = { dec -> senderXfer.handlePeerDecision(dec) }

            senderXfer.onJobUpdated = { if (it.state == TransferJob.State.COMPLETED) senderDone.countDown() }
            receiverXfer.onJobUpdated = { if (it.state == TransferJob.State.COMPLETED) receiverDone.countDown() }

            senderXfer.sendFilesOrFolders(
                entries = listOf(collidingFile, subFolder),
                peerName = "Mac",
                peerHost = "127.0.0.1",
                senderLabel = "Android"
            )

            assertTrue("Sender did not finish resumable parallel transfer", senderDone.await(15, TimeUnit.SECONDS))
            assertTrue("Receiver did not finish resumable parallel transfer", receiverDone.await(15, TimeUnit.SECONDS))

            assertArrayEquals(protectedBytes, existingProtected.readBytes())
            assertArrayEquals(collidingFile.readBytes(), File(dstDir, "notes (2).txt").readBytes())

            val resumedVideo = File(dstSubFolder, "clip_4k.mp4")
            assertTrue("Resumed video missing in subfolder", resumedVideo.exists())
            assertFalse("Temporary .part file was not promoted", partFile.exists())
            assertArrayEquals("Resumed file bytes did not match original SHA-256 stream", videoBytes, resumedVideo.readBytes())
        } finally {
            senderXfer.stop()
            receiverXfer.stop()
            tempRoot.deleteRecursively()
        }
    }
}
