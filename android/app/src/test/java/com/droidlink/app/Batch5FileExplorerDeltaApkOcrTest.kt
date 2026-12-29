// Built with DroidLink by Vaibhav Tripathi.
package com.droidlink.app

import android.util.Base64
import androidx.test.core.app.ApplicationProvider
import com.droidlink.app.installer.ApkInstallVerifier
import com.droidlink.app.installer.ApkVerificationResult
import com.droidlink.app.ocr.OcrEntityParser
import com.droidlink.app.protocol.CameraRollFetchPayload
import com.droidlink.app.protocol.CameraRollThumbPayload
import com.droidlink.app.protocol.DeltaConflictPayload
import com.droidlink.app.protocol.DroidLinkTransportRouter
import com.droidlink.app.protocol.FsDeletePayload
import com.droidlink.app.protocol.FsListPayload
import com.droidlink.app.protocol.FsMkdirPayload
import com.droidlink.app.protocol.FsRangePullPayload
import com.droidlink.app.protocol.FsRangePushPayload
import com.droidlink.app.protocol.FsRenamePayload
import com.droidlink.app.protocol.MessageTypes
import com.droidlink.app.protocol.ProtocolCodec
import com.droidlink.app.security.RemoteFileBiometricGate
import com.droidlink.app.sync.DeltaPatch
import com.droidlink.app.sync.DeltaSyncEngine
import com.droidlink.app.sync.DeltaSyncException
import com.droidlink.app.sync.DeltaSyncResolution
import com.droidlink.app.transfer.DeltaConflictResolutionChoice
import com.droidlink.app.transfer.FileAndFolderSyncModule
import com.droidlink.app.vfs.AndroidVfsModule
import com.droidlink.app.vfs.VfsPathGuard
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.KSerializer
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.ConscryptMode
import java.io.File
import java.nio.file.Files
import java.util.UUID

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], application = android.app.Application::class)
@ConscryptMode(ConscryptMode.Mode.OFF)
class Batch5FileExplorerDeltaApkOcrTest {

    private class RecordingRouter : DroidLinkTransportRouter {
        override val localDeviceId: String = "android-batch5-test"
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

    private fun makeTempDir(prefix: String): File {
        val dir = Files.createTempDirectory(prefix).toFile()
        dir.deleteOnExit()
        return dir
    }

    // =========================================================================
    // [FEAT-1] VFS Canonical Path-Traversal Guard, Symlink Escape & Biometric Gate
    // =========================================================================

    @Test
    fun `FEAT-1 VfsPathGuard blocks traversal, encoded dots, system dirs, and symlink escapes`() {
        val root = makeTempDir("droidlink_vfs_root")
        val outsideDir = makeTempDir("droidlink_vfs_outside")
        try {
            val dcim = File(root, "DCIM/Camera").apply { mkdirs() }
            val photo = File(dcim, "IMG_001.jpg").apply { writeText("jpeg-bytes") }
            val secretOutside = File(outsideDir, "secret.txt").apply { writeText("top-secret") }

            val guard = VfsPathGuard(listOf(root))

            // Valid paths (including Android shared storage aliases) resolve inside root
            val resolvedPhoto = guard.resolve("/DCIM/Camera/IMG_001.jpg").getOrThrow()
            assertEquals(photo.canonicalFile, resolvedPhoto)
            assertEquals("/DCIM/Camera/IMG_001.jpg", guard.toVirtualPath(resolvedPhoto))

            val resolvedSdcardAlias = guard.resolve("/sdcard/DCIM/Camera/IMG_001.jpg").getOrThrow()
            assertEquals(photo.canonicalFile, resolvedSdcardAlias)

            val resolvedStorageAlias = guard.resolve("/storage/emulated/0/DCIM/Camera").getOrThrow()
            assertEquals(dcim.canonicalFile, resolvedStorageAlias)

            // Traversal, encoded traversal, null bytes, Windows paths, and system directories MUST fail
            val maliciousPaths = listOf(
                "/../etc/passwd",
                "/DCIM/../../etc/hosts",
                "/%2e%2e/secret",
                "/DCIM/%2f..%5csecret",
                "/DCIM/file\u0000.jpg",
                "C:\\Windows\\System32",
                "~/Library/Keychains",
                "/data/data/com.droidlink.app/databases",
                "/system/build.prop",
                "/proc/self/environ",
                "/etc/hosts"
            )
            for (bad in maliciousPaths) {
                assertTrue("Expected guard to reject '$bad'", guard.resolve(bad).isFailure)
            }

            // Symlink inside root pointing outside root MUST be blocked by canonical check
            val escapingLink = File(root, "escape_link").toPath()
            Files.createSymbolicLink(escapingLink, secretOutside.toPath())
            assertTrue(
                "Expected symlink escaping root to be rejected",
                guard.resolve("/escape_link").isFailure
            )
        } finally {
            root.deleteRecursively()
            outsideDir.deleteRecursively()
        }
    }

    @Test
    fun `FEAT-1 AndroidVfsModule enforces biometric gate and executes mkdir, range push, pull, rename, delete`() = runBlocking {
        val root = makeTempDir("droidlink_vfs_mod")
        try {
            val ctx = ApplicationProvider.getApplicationContext<android.app.Application>()
            val router = RecordingRouter()
            var requireBiometric = true
            val gate = RemoteFileBiometricGate(requireBiometricProvider = { requireBiometric })
            val vfs = AndroidVfsModule(
                context = ctx,
                router = router,
                pathGuard = VfsPathGuard(listOf(root)),
                biometricGate = gate
            )

            // 1. Before biometric approval, VFS list is denied cleanly
            val denied = vfs.handleList(FsListPayload(requestId = "r1", path = "/"), peerDeviceId = "mac-1")
            assertEquals(AndroidVfsModule.BIOMETRIC_REQUIRED_ERROR, denied.errorMessage)
            assertTrue(denied.entries.isEmpty())

            // 2. After biometric approval, mkdir + range push + SHA-256 verification succeed
            gate.grantBiometricApproval("mac-1")
            val mkdirRes = vfs.handleMkdir(FsMkdirPayload(requestId = "r2", path = "/Projects/Docs"), "mac-1")
            assertTrue(mkdirRes.success)
            assertEquals("/Projects/Docs", mkdirRes.resultingPath)

            val content = "DroidLink v3.1.0 Zero-ADB mTLS VFS payload".toByteArray()
            val validSha = AndroidVfsModule.sha256Hex(content)
            val b64 = Base64.encodeToString(content, Base64.NO_WRAP)

            // Corrupted chunk SHA-256 MUST be rejected
            val badPush = vfs.handleRangePush(
                FsRangePushPayload(
                    requestId = "r3",
                    path = "/Projects/Docs/readme.txt",
                    offsetBytes = 0L,
                    totalBytes = content.size.toLong(),
                    dataBase64 = b64,
                    chunkSha256 = "0".repeat(64),
                    truncate = true,
                    commit = true
                ),
                peerDeviceId = "mac-1"
            )
            assertFalse(badPush.success)
            assertTrue(badPush.errorMessage?.contains("SHA-256") == true)

            // Valid push writes file and returns matching SHA-256
            val okPush = vfs.handleRangePush(
                FsRangePushPayload(
                    requestId = "r4",
                    path = "/Projects/Docs/readme.txt",
                    offsetBytes = 0L,
                    totalBytes = content.size.toLong(),
                    dataBase64 = b64,
                    chunkSha256 = validSha,
                    truncate = true,
                    commit = true
                ),
                peerDeviceId = "mac-1"
            )
            assertTrue(okPush.success)
            assertEquals(validSha, okPush.verifiedSha256)

            // Range pull returns exact bytes + matching chunk SHA-256
            val pull = vfs.handleRangePull(
                FsRangePullPayload(requestId = "r5", path = "/Projects/Docs/readme.txt", offsetBytes = 0L, lengthBytes = 1024),
                peerDeviceId = "mac-1"
            )
            assertTrue(pull.eof)
            assertEquals(validSha, pull.chunkSha256)
            assertArrayEquals(content, Base64.decode(pull.dataBase64, Base64.DEFAULT))

            // Rename + Delete (move to trash)
            val rename = vfs.handleRename(
                FsRenamePayload(requestId = "r6", sourcePath = "/Projects/Docs/readme.txt", destinationPath = "/Projects/Docs/notes.txt"),
                peerDeviceId = "mac-1"
            )
            assertTrue(rename.success)
            assertEquals("/Projects/Docs/notes.txt", rename.resultingPath)

            val del = vfs.handleDelete(
                FsDeletePayload(requestId = "r7", path = "/Projects/Docs/notes.txt", moveToTrash = true),
                peerDeviceId = "mac-1"
            )
            assertTrue(del.success)
            assertFalse(File(root, "Projects/Docs/notes.txt").exists())
        } finally {
            root.deleteRecursively()
        }
    }

    // =========================================================================
    // [FEAT-21] Rolling-Hash Delta Sync Patching, 3-Way Conflicts & Camera Roll Lazy Fetch
    // =========================================================================

    @Test
    fun `FEAT-21 DeltaSyncEngine rolling hash, patch round-trip, wire codec, and 3-way conflict detection`() {
        // Verify Adler-32 rolling step matches direct recomputation across sliding window
        val sample = ByteArray(1024) { ((it * 37 + 13) and 0xFF).toByte() }
        val window = 128
        var rolling = DeltaSyncEngine.rollingHash(sample, 0, window)
        for (i in 1..(sample.size - window)) {
            rolling = DeltaSyncEngine.rollHash(rolling, sample[i - 1], sample[i + window - 1], window)
            val direct = DeltaSyncEngine.rollingHash(sample, i, i + window)
            assertEquals("Rolling hash drifted at offset $i", direct, rolling)
        }

        // Build a 16 KiB base document and insert a small edit in the middle
        val base = ByteArray(16_384) { ((it * 19 + 7) and 0xFF).toByte() }
        val edited = base.copyOf()
        val editMarker = "DROIDLINK-DELTA-EDIT-V310".toByteArray()
        System.arraycopy(editMarker, 0, edited, 4096 + 32, editMarker.size)

        val baseSig = DeltaSyncEngine.computeSignature(
            data = base,
            relativePath = "Docs/spec.md",
            blockSize = 1024,
            modifiedMs = 1_750_000_000_000L,
            revisionId = "rev-1"
        )
        val patch = DeltaSyncEngine.computePatch(
            baseSignature = baseSig,
            targetData = edited,
            targetRevisionId = "rev-2"
        )

        // Most unchanged 1 KiB blocks must be copied rather than sent literally
        assertTrue("Expected savedBytes > 12000, got ${patch.savedBytes}", patch.savedBytes >= 14_000L)
        assertTrue("Expected literalBytes <= 2048, got ${patch.literalBytes}", patch.literalBytes <= 2048L)

        // Wire payload round-trip + applyPatch reproduces exact byte-for-byte target
        val wirePatch = patch.toWirePayload(syncRootId = "default_sync")
        val decodedPatch = DeltaPatch.fromWirePayload(wirePatch)
        val reconstructed = DeltaSyncEngine.applyPatch(decodedPatch, base)
        assertArrayEquals(edited, reconstructed)

        // Applying patch against mismatched base data MUST fail with DeltaSyncException
        var threw = false
        try {
            DeltaSyncEngine.applyPatch(decodedPatch, ByteArray(16_384) { 0x42 })
        } catch (_: DeltaSyncException) {
            threw = true
        }
        assertTrue("Expected DeltaSyncException for mismatched base data", threw)

        // Deterministic 3-way conflict detection
        val ancestorSha = DeltaSyncEngine.sha256Hex("v1".toByteArray())
        val localEditSha = DeltaSyncEngine.sha256Hex("v2-android".toByteArray())
        val remoteEditSha = DeltaSyncEngine.sha256Hex("v2-mac".toByteArray())

        assertEquals(
            DeltaSyncResolution.IDENTICAL,
            DeltaSyncEngine.detectConflict("a.txt", ancestorSha, localEditSha, localEditSha, 10, 20, "and", "mac").resolution
        )
        assertEquals(
            DeltaSyncResolution.FAST_FORWARD_LOCAL,
            DeltaSyncEngine.detectConflict("a.txt", ancestorSha, ancestorSha, remoteEditSha, 10, 20, "and", "mac").resolution
        )
        assertEquals(
            DeltaSyncResolution.FAST_FORWARD_REMOTE,
            DeltaSyncEngine.detectConflict("a.txt", ancestorSha, localEditSha, ancestorSha, 20, 10, "and", "mac").resolution
        )

        val conflict = DeltaSyncEngine.detectConflict(
            relativePath = "notes/plan.md",
            commonAncestorSha256 = ancestorSha,
            localSha256 = localEditSha,
            remoteSha256 = remoteEditSha,
            localModifiedMs = 1_750_000_050_000L,
            remoteModifiedMs = 1_750_000_060_000L,
            localDeviceId = "pixel-9",
            remoteDeviceId = "macbook-pro"
        )
        assertEquals(DeltaSyncResolution.CONFLICT, conflict.resolution)
        assertEquals("notes/plan.conflict-macbook-pro-1750000060000.md", conflict.conflictCopyPath)
    }

    @Test
    fun `FEAT-21 FileAndFolderSyncModule applies delta patch, resolves conflicts, and tracks Camera Roll lazy state`() = runBlocking {
        val syncRoot = makeTempDir("droidlink_delta_sync_mod")
        try {
            val ctx = ApplicationProvider.getApplicationContext<android.app.Application>()
            val router = RecordingRouter()
            val module = FileAndFolderSyncModule(
                context = ctx,
                router = router,
                macHostProvider = { "127.0.0.1" },
                customSyncRoot = syncRoot
            )

            // Seed local file and apply incoming wire delta_patch
            val baseBytes = ByteArray(8192) { ((it * 11 + 3) and 0xFF).toByte() }
            val updatedBytes = baseBytes.copyOf().also { it[2048] = 0x7F; it[2049] = 0x55 }
            val localFile = File(syncRoot, "report.bin").apply { writeBytes(baseBytes) }

            val sig = DeltaSyncEngine.computeSignature(baseBytes, "report.bin", blockSize = 1024, revisionId = "r1")
            val patchPayload = DeltaSyncEngine.computePatch(sig, updatedBytes, "r2").toWirePayload("default_sync")
            val patchEnvelope = ProtocolCodec.decodeRaw(
                ProtocolCodec.encodeEnvelope(
                    type = MessageTypes.DELTA_PATCH,
                    deviceId = "mac-peer",
                    payload = patchPayload,
                    serializer = com.droidlink.app.protocol.DeltaPatchPayload.serializer()
                )
            )
            module.handle(patchEnvelope)

            assertArrayEquals(updatedBytes, localFile.readBytes())
            assertTrue(router.sentFrames.any { it.first == MessageTypes.DELTA_PATCH_ACK })

            // Inject incoming delta conflict and resolve with KEEP_BOTH
            val conflictPayload = DeltaConflictPayload(
                syncRootId = "default_sync",
                relativePath = "report.bin",
                commonAncestorSha256 = sig.fileSha256Hex,
                localSha256 = DeltaSyncEngine.sha256Hex(updatedBytes),
                remoteSha256 = DeltaSyncEngine.sha256Hex("mac-divergent".toByteArray()),
                localModifiedMs = 1000L,
                remoteModifiedMs = 2000L,
                localDeviceId = "android-1",
                remoteDeviceId = "mac-peer",
                resolution = "conflict",
                conflictCopyPath = "report.conflict-mac-peer-2000.bin"
            )
            val conflictEnvelope = ProtocolCodec.decodeRaw(
                ProtocolCodec.encodeEnvelope(
                    type = MessageTypes.DELTA_CONFLICT,
                    deviceId = "mac-peer",
                    payload = conflictPayload,
                    serializer = DeltaConflictPayload.serializer()
                )
            )
            module.handle(conflictEnvelope)
            assertEquals(1, module.pendingDeltaConflicts.value.size)

            module.resolveDeltaConflict(
                relativePath = "report.bin",
                choice = DeltaConflictResolutionChoice.KEEP_BOTH,
                peerDeviceId = "mac-peer"
            )
            assertTrue(module.pendingDeltaConflicts.value.isEmpty())
            assertTrue(File(syncRoot, "report.conflict-mac-peer-2000.bin").exists())

            // Camera Roll lazy preview: thumbnail request does NOT trigger full original fetch
            val thumbEnv = ProtocolCodec.decodeRaw(
                ProtocolCodec.encodeEnvelope(
                    type = MessageTypes.CAMERA_ROLL_THUMB,
                    deviceId = "mac-peer",
                    payload = CameraRollThumbPayload(mediaIds = listOf("999999")),
                    serializer = CameraRollThumbPayload.serializer()
                )
            )
            module.handle(thumbEnv)
            assertTrue(router.sentFrames.any { it.first == MessageTypes.CAMERA_ROLL_THUMB_RESPONSE })
            assertEquals(0, module.cameraRollLazyState.value.fullOriginalsFetchedCount)

            val fetchEnv = ProtocolCodec.decodeRaw(
                ProtocolCodec.encodeEnvelope(
                    type = MessageTypes.CAMERA_ROLL_FETCH,
                    deviceId = "mac-peer",
                    payload = CameraRollFetchPayload(mediaId = "999999"),
                    serializer = CameraRollFetchPayload.serializer()
                )
            )
            module.handle(fetchEnv)
            assertTrue(router.sentFrames.any { it.first == MessageTypes.CAMERA_ROLL_FETCH_RESPONSE })
        } finally {
            syncRoot.deleteRecursively()
        }
    }

    // =========================================================================
    // [FEAT-14] Zero-ADB Wireless .apk SHA-256 Verification Guard
    // =========================================================================

    @Test
    fun `FEAT-14 ApkInstallVerifier validates SHA-256 and rejects tampered, oversized, or non-APK payloads`() {
        val dir = makeTempDir("droidlink_apk_verify")
        try {
            val apkBytes = "PK\u0003\u0004synthetic-apk-payload-${UUID.randomUUID()}".toByteArray()
            val apkFile = File(dir, "sample-release.apk").apply { writeBytes(apkBytes) }
            val validSha = ApkInstallVerifier.computeFileSha256(apkFile)

            // Valid APK passes verification
            val valid = ApkInstallVerifier.verifyApkFile(
                file = apkFile,
                expectedFileName = "sample-release.apk",
                expectedSha256 = validSha.uppercase(),
                expectedSizeBytes = apkBytes.size.toLong()
            )
            assertTrue(valid is ApkVerificationResult.Valid)
            assertEquals(validSha, (valid as ApkVerificationResult.Valid).sha256Hex)

            // Tampered SHA-256 fails
            val badHash = ApkInstallVerifier.verifyApkFile(
                file = apkFile,
                expectedFileName = "sample-release.apk",
                expectedSha256 = "f".repeat(64),
                expectedSizeBytes = apkBytes.size.toLong()
            )
            assertTrue(badHash is ApkVerificationResult.Rejected)

            // Wrong extension & traversal filename fail
            assertFalse(ApkInstallVerifier.isSafeApkFileName("../evil.apk"))
            assertFalse(ApkInstallVerifier.isSafeApkFileName("script.sh"))
            assertTrue(ApkInstallVerifier.isSafeApkFileName("DroidLink-v3.1.0.APK"))

            val badExt = ApkInstallVerifier.verifyApkFile(
                file = apkFile,
                expectedFileName = "payload.dex",
                expectedSha256 = validSha,
                expectedSizeBytes = apkBytes.size.toLong()
            )
            assertTrue(badExt is ApkVerificationResult.Rejected)

            // Size mismatch fails
            val badSize = ApkInstallVerifier.verifyApkFile(
                file = apkFile,
                expectedFileName = "sample-release.apk",
                expectedSha256 = validSha,
                expectedSizeBytes = apkBytes.size.toLong() + 10L
            )
            assertTrue(badSize is ApkVerificationResult.Rejected)
        } finally {
            dir.deleteRecursively()
        }
    }

    // =========================================================================
    // [FEAT-10] 100% On-Device OCR Entity Parsing (URLs, UPI IDs, Tracking, QR)
    // =========================================================================

    @Test
    fun `FEAT-10 OcrEntityParser extracts URLs, UPI VPAs, shipment tracking numbers, and QR payloads accurately`() {
        val sampleText = """
            Order confirmed! Track on https://track.example.org/pkg/42 or www.courier-hub.in/status.
            Pay Rs 499 to vaibhav.tripathi@okicici (Support email: help@gmail.com should NOT be a UPI ID).
            UPS: 1Z999AA10123456784
            India Post: EM123456789IN
            AWB No: DL9876543210
            QR: upi://pay?pa=merchant99@ybl&pn=CoffeeShop&am=150
        """.trimIndent()

        val entities = OcrEntityParser.extract(
            text = sampleText,
            detectedQrPayloads = listOf("WIFI:T:WPA;S:Studio5G;P:secret123;;")
        )

        assertTrue(entities.urls.contains("https://track.example.org/pkg/42"))
        assertTrue(entities.urls.contains("https://www.courier-hub.in/status"))

        assertTrue(entities.upiIds.contains("vaibhav.tripathi@okicici"))
        assertTrue(entities.upiIds.contains("merchant99@ybl"))
        assertFalse("Standard email must not be misclassified as UPI ID", entities.upiIds.contains("help@gmail.com"))
        assertFalse("Email prefix must not be misclassified as UPI ID", entities.upiIds.contains("help@gmail"))

        assertTrue(entities.trackingNumbers.contains("1Z999AA10123456784"))
        assertTrue(entities.trackingNumbers.contains("EM123456789IN"))
        assertTrue(entities.trackingNumbers.contains("DL9876543210"))

        assertTrue(entities.qrPayloads.contains("WIFI:T:WPA;S:Studio5G;P:secret123;;"))
        assertNotNull(entities.qrPayloads.firstOrNull { it.startsWith("upi://pay?") })
    }
}
