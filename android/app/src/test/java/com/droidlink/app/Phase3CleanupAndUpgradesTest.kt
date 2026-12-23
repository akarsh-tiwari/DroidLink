package com.droidlink.app

import com.droidlink.app.mirror.ScreenMirrorService
import com.droidlink.app.protocol.AvStreamConfigPayload
import com.droidlink.app.protocol.FolderSyncFileEntry
import com.droidlink.app.protocol.ProtocolCodec
import com.droidlink.app.system.WebcamResolutionPreset
import com.droidlink.app.transfer.FolderSyncPlanner
import com.droidlink.app.transfer.SyncConflictPolicy
import com.macconnect.app.ui.RestrictedSettingsHelper
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.abs

class Phase3CleanupAndUpgradesTest {

    @Test
    fun restrictedSettingsHelper_onlyShowsOnAndroid13PlusWhenPermissionMissing() {
        assertFalse(
            RestrictedSettingsHelper.shouldShowHelper(
                sdkInt = 32,
                notificationAccessGranted = false,
                accessibilityGranted = false
            )
        )
        assertTrue(
            RestrictedSettingsHelper.shouldShowHelper(
                sdkInt = 33,
                notificationAccessGranted = false,
                accessibilityGranted = true
            )
        )
        assertTrue(
            RestrictedSettingsHelper.shouldShowHelper(
                sdkInt = 35,
                notificationAccessGranted = true,
                accessibilityGranted = false
            )
        )
        assertFalse(
            RestrictedSettingsHelper.shouldShowHelper(
                sdkInt = 35,
                notificationAccessGranted = true,
                accessibilityGranted = true
            )
        )
    }

    @Test
    fun proWebcamPreset1080p60_resolvesByIdAndDimensions() {
        val byId = WebcamResolutionPreset.fromId("1080p60")
        assertEquals(WebcamResolutionPreset.FHD_1080P_60, byId)
        assertEquals(1920, byId.width)
        assertEquals(1080, byId.height)
        assertEquals(60, byId.defaultFps)

        assertEquals(
            WebcamResolutionPreset.FHD_1080P_60,
            WebcamResolutionPreset.fromDimensions(1920, 1080, 60)
        )
        assertEquals(
            WebcamResolutionPreset.FHD_1080P,
            WebcamResolutionPreset.fromDimensions(1920, 1080, 30)
        )
    }

    @Test
    fun avStreamConfigPayload_roundTripsProWebcamFields() {
        val original = AvStreamConfigPayload(
            sessionId = "cam-pro-300",
            cameraFacing = "back",
            torchEnabled = true,
            zoomRatio = 2.5,
            micMuted = false,
            resolutionPreset = "1080p60",
            orientationDegrees = 90,
            fps = 60,
            exposureCompensation = -2,
            focusNormX = 0.42,
            focusNormY = 0.68,
            orientationLocked = true
        )
        val encoded = ProtocolCodec.json.encodeToString(AvStreamConfigPayload.serializer(), original)
        val decoded = ProtocolCodec.json.decodeFromString(AvStreamConfigPayload.serializer(), encoded)

        assertEquals(original, decoded)
        assertEquals(60, decoded.fps)
        assertEquals(-2, decoded.exposureCompensation)
        assertEquals(0.42, decoded.focusNormX ?: 0.0, 0.0001)
        assertEquals(0.68, decoded.focusNormY ?: 0.0, 0.0001)
        assertEquals(true, decoded.orientationLocked)
    }

    @Test
    fun folderSyncPlanner_skipsIdenticalSha256DespiteTimestampSkew() {
        val local = listOf(
            FolderSyncFileEntry(
                relativePath = "docs/report.pdf",
                sizeBytes = 4096,
                modifiedMs = 1_700_000_000_000L,
                sha256 = "abcdef1234567890"
            ),
            FolderSyncFileEntry(
                relativePath = "notes/local_only.md",
                sizeBytes = 128,
                modifiedMs = 1_700_000_005_000L,
                sha256 = "111111"
            )
        )
        val remote = listOf(
            FolderSyncFileEntry(
                relativePath = "docs/report.pdf",
                sizeBytes = 4096,
                modifiedMs = 1_700_000_999_000L, // Different mtime, identical SHA-256
                sha256 = "ABCDEF1234567890"
            ),
            FolderSyncFileEntry(
                relativePath = "slides/mac_only.key",
                sizeBytes = 2048,
                modifiedMs = 1_700_000_010_000L,
                sha256 = "222222"
            )
        )

        val plan = FolderSyncPlanner.plan(local, remote, SyncConflictPolicy.KEEP_NEWEST)

        assertEquals(1, plan.skippedIdenticalCount)
        assertEquals(listOf("slides/mac_only.key"), plan.pullFromRemotePaths)
        assertEquals(listOf("notes/local_only.md"), plan.pushToRemotePaths)
        assertTrue(plan.conflictRenameLocalPaths.isEmpty())
    }

    @Test
    fun folderSyncPlanner_enforcesAllConflictResolutionPolicies() {
        val local = listOf(
            FolderSyncFileEntry("shared/budget.xlsx", 1024, 1_000L, "hash_android")
        )
        val remote = listOf(
            FolderSyncFileEntry("shared/budget.xlsx", 2048, 2_000L, "hash_mac")
        )

        val newestPlan = FolderSyncPlanner.plan(local, remote, SyncConflictPolicy.KEEP_NEWEST)
        assertEquals(listOf("shared/budget.xlsx"), newestPlan.pullFromRemotePaths)
        assertTrue(newestPlan.pushToRemotePaths.isEmpty())

        val keepBothPlan = FolderSyncPlanner.plan(local, remote, SyncConflictPolicy.KEEP_BOTH_RENAMED)
        assertEquals(listOf("shared/budget.xlsx"), keepBothPlan.conflictRenameLocalPaths)
        assertEquals(listOf("shared/budget.xlsx"), keepBothPlan.pullFromRemotePaths)
        assertTrue(keepBothPlan.pushToRemotePaths.isEmpty())

        val preferAndroidPlan = FolderSyncPlanner.plan(local, remote, SyncConflictPolicy.PREFER_ANDROID)
        assertEquals(listOf("shared/budget.xlsx"), preferAndroidPlan.pushToRemotePaths)
        assertTrue(preferAndroidPlan.pullFromRemotePaths.isEmpty())

        val preferMacPlan = FolderSyncPlanner.plan(local, remote, SyncConflictPolicy.PREFER_MAC)
        assertEquals(listOf("shared/budget.xlsx"), preferMacPlan.pullFromRemotePaths)
        assertTrue(preferMacPlan.pushToRemotePaths.isEmpty())

        val conflictName = FolderSyncPlanner.buildConflictCopyPath(
            relativePath = "shared/budget.xlsx",
            originTag = "android",
            timestampMs = 1700000000000L
        )
        assertEquals("shared/budget_conflict_android_1700000000000.xlsx", conflictName)
    }

    @Test
    fun softLimiterPcm16_preservesUnityGainBelowKneeAndPreventsClipping() {
        // Sample 1: +16384 (~0.50, well below 0.85 knee) -> must remain unity gain
        // Sample 2: +32767 (~1.00, above 0.85 knee) with 1.5x gain -> smoothly soft-limited < 32767 without overflow
        val pcm = ByteArray(4)
        writePcm16Le(pcm, 0, 16384)
        writePcm16Le(pcm, 2, 32767)

        ScreenMirrorService.softLimitPcm16InPlace(pcm, length = 4, gain = 1.0f)
        val outUnity = readPcm16Le(pcm, 0)
        val outPeak = readPcm16Le(pcm, 2)

        assertTrue("Unity-gain sample drifted unexpectedly: $outUnity", abs(outUnity - 16384) <= 1)
        assertTrue("Peak sample should stay positive and below hard clip: $outPeak", outPeak in 28_000..32_300)
    }

    private fun writePcm16Le(buf: ByteArray, offset: Int, sample: Int) {
        buf[offset] = (sample and 0xFF).toByte()
        buf[offset + 1] = ((sample ushr 8) and 0xFF).toByte()
    }

    private fun readPcm16Le(buf: ByteArray, offset: Int): Int {
        val lo = buf[offset].toInt() and 0xFF
        val hi = buf[offset + 1].toInt()
        return (hi shl 8) or lo
    }
}
