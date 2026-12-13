package com.droidlink.app

import android.content.Context
import androidx.room.Room
import androidx.test.core.app.ApplicationProvider
import com.droidlink.app.productivity.db.DroidLinkProductivityDatabase
import com.droidlink.app.protocol.ClipboardFileHandlePayload
import com.droidlink.app.protocol.ClipboardFilePullPayload
import com.droidlink.app.protocol.ClipboardPinnedSyncPayload
import com.droidlink.app.protocol.DroidLinkTransportRouter
import com.droidlink.app.protocol.MessageTypes
import com.droidlink.app.protocol.PinnedSnippetItem
import com.droidlink.app.protocol.ProtocolCodec
import com.droidlink.app.transfer.ClipboardHistoryModule
import com.droidlink.app.transfer.ScreenshotDetectionFilter
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.KSerializer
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

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], application = android.app.Application::class)
@ConscryptMode(ConscryptMode.Mode.OFF)
class Phase3ClipboardAndScreenshotTest {

    @Test
    fun `ClipboardHistoryModule syncs Pinned Snippets with LWW and handles Cross-Device File Copy-Paste`() = runBlocking {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val db = Room.inMemoryDatabaseBuilder(context, DroidLinkProductivityDatabase::class.java)
            .allowMainThreadQueries()
            .build()
        val tempDir = Files.createTempDirectory("droidlink-clip-file-test").toFile()
        val sampleFile = File(tempDir, "design_deck.pdf").apply { writeText("PDF-CONTENT-12345") }

        val sent = mutableListOf<Pair<String, String>>()
        val router = object : DroidLinkTransportRouter {
            override val localDeviceId: String = "android-clip"
            override suspend fun <T> send(type: String, payload: T, serializer: KSerializer<T>, targetDeviceId: String?) {
                sent += type to ProtocolCodec.encodeEnvelope(type, localDeviceId, targetDeviceId, payload, serializer)
            }
        }

        try {
            var servedFile: File? = null
            var servedTransferId: String? = null
            val module = ClipboardHistoryModule(
                context = context,
                router = router,
                pinnedDao = db.pinnedSnippetDao(),
                onServeLocalFileHandle = { file, _, transferId ->
                    servedFile = file
                    servedTransferId = transferId
                }
            )

            // Pin snippet locally & verify DB + outbound sync
            val pinned = module.pinSnippet("SSH Host", "ssh dev@192.168.1.50", snippetId = "snip-1")
            assertEquals("SSH Host", pinned.title)
            assertNotNull(db.pinnedSnippetDao().getById("snip-1"))
            assertTrue(sent.any { it.first == MessageTypes.CLIPBOARD_PINNED_SYNC })

            // Remote newer edit overwrites local snippet via LWW
            val remoteNewer = PinnedSnippetItem(
                snippetId = "snip-1",
                title = "SSH Prod",
                text = "ssh prod@10.0.0.5",
                updatedAtMs = pinned.updatedAtMs + 5_000L,
                isDeleted = false
            )
            val syncEnv = ProtocolCodec.encodeEnvelope(
                type = MessageTypes.CLIPBOARD_PINNED_SYNC,
                deviceId = "mac-1",
                targetDeviceId = "android-clip",
                payload = ClipboardPinnedSyncPayload(listOf(remoteNewer)),
                serializer = ClipboardPinnedSyncPayload.serializer()
            )
            module.handle(ProtocolCodec.decodeRaw(syncEnv))
            assertEquals("SSH Prod", db.pinnedSnippetDao().getById("snip-1")?.title)

            // Remote stale edit is rejected
            val remoteStale = remoteNewer.copy(title = "Stale Title", updatedAtMs = pinned.updatedAtMs - 10_000L)
            val staleEnv = ProtocolCodec.encodeEnvelope(
                type = MessageTypes.CLIPBOARD_PINNED_SYNC,
                deviceId = "mac-1",
                targetDeviceId = "android-clip",
                payload = ClipboardPinnedSyncPayload(listOf(remoteStale)),
                serializer = ClipboardPinnedSyncPayload.serializer()
            )
            module.handle(ProtocolCodec.decodeRaw(staleEnv))
            assertEquals("SSH Prod", db.pinnedSnippetDao().getById("snip-1")?.title)

            // Cross-device File Copy-Paste: stage local file, receive pull request from Mac
            val stagedHandle = module.stageLocalFileHandle(sampleFile, "application/pdf")
            assertEquals("design_deck.pdf", stagedHandle.fileName)
            assertEquals(sampleFile.length(), stagedHandle.sizeBytes)
            assertTrue(stagedHandle.sha256.length == 64)

            val pullEnv = ProtocolCodec.encodeEnvelope(
                type = MessageTypes.CLIPBOARD_FILE_PULL,
                deviceId = "mac-1",
                targetDeviceId = "android-clip",
                payload = ClipboardFilePullPayload(handleId = stagedHandle.handleId, transferId = "xfer-pull-1"),
                serializer = ClipboardFilePullPayload.serializer()
            )
            module.handle(ProtocolCodec.decodeRaw(pullEnv))
            assertEquals(sampleFile, servedFile)
            assertEquals("xfer-pull-1", servedTransferId)

            // Remote Mac file handle received & pull requested
            val macHandle = ClipboardFileHandlePayload(
                handleId = "mac-file-99",
                fileName = "archive.zip",
                mimeType = "application/zip",
                sizeBytes = 1024L,
                sha256 = "ef".repeat(32),
                sourcePlatform = "macos",
                createdAtMs = 1750000L
            )
            val handleEnv = ProtocolCodec.encodeEnvelope(
                type = MessageTypes.CLIPBOARD_FILE_HANDLE,
                deviceId = "mac-1",
                targetDeviceId = "android-clip",
                payload = macHandle,
                serializer = ClipboardFileHandlePayload.serializer()
            )
            module.handle(ProtocolCodec.decodeRaw(handleEnv))
            assertEquals("archive.zip", module.remoteFileHandle.value?.fileName)
        } finally {
            db.close()
            tempDir.deleteRecursively()
        }
    }

    @Test
    fun `ScreenshotDetectionFilter strictly filters Screenshots directory and debounces duplicates`() {
        val filter = ScreenshotDetectionFilter(debounceWindowMs = 1_500L)

        // Accepts real Screenshots paths
        assertTrue(filter.isScreenshotPath("Pictures/Screenshots/", "Screenshots", "Screenshot_20260501.png"))
        assertTrue(filter.isScreenshotPath("DCIM/Screenshots/", "Screenshots", "Screenshot_20260501.jpg"))

        // Rejects Camera, Downloads, WhatsApp, and .pending files
        assertFalse(filter.isScreenshotPath("DCIM/Camera/", "Camera", "IMG_20260501.jpg"))
        assertFalse(filter.isScreenshotPath("Download/", "Download", "photo.png"))
        assertFalse(filter.isScreenshotPath("Pictures/Screenshots/", "Screenshots", ".pending-1234-Screenshot.png"))

        // Debounces identical mediaId and rapid duplicate filename bursts
        assertTrue(filter.shouldDispatch("101", "Screenshot_1.png", nowMs = 10_000L))
        assertFalse(filter.shouldDispatch("101", "Screenshot_1.png", nowMs = 10_500L))
        assertFalse(filter.shouldDispatch("102", "Screenshot_1.png", nowMs = 11_000L))
        assertTrue(filter.shouldDispatch("103", "Screenshot_2.png", nowMs = 11_200L))
    }
}
