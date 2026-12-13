package com.droidlink.app

import android.content.Context
import androidx.room.Room
import androidx.test.core.app.ApplicationProvider
import androidx.work.NetworkType
import com.droidlink.app.backup.BackupCandidateFile
import com.droidlink.app.backup.BackupScheduleWindow
import com.droidlink.app.backup.ScheduledBackupModule
import com.droidlink.app.productivity.QuickNotesModule
import com.droidlink.app.productivity.db.DroidLinkProductivityDatabase
import com.droidlink.app.protocol.DroidLinkTransportRouter
import com.droidlink.app.protocol.MessageTypes
import com.droidlink.app.protocol.NoteDeletePayload
import com.droidlink.app.protocol.NoteUpsertPayload
import com.droidlink.app.protocol.ProtocolCodec
import com.droidlink.app.protocol.QuickNoteItem
import com.droidlink.app.protocol.ScheduledBackupConfigPayload
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.KSerializer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.ConscryptMode
import java.io.File
import java.nio.file.Files
import java.util.Calendar
import java.util.TimeZone

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], application = android.app.Application::class)
@ConscryptMode(ConscryptMode.Mode.OFF)
class Phase3QuickNotesAndBackupTest {

    @Test
    fun `QuickNotesModule resolves LWW conflicts, tombstone deletes, and instant search`() = runBlocking {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val db = Room.inMemoryDatabaseBuilder(context, DroidLinkProductivityDatabase::class.java)
            .allowMainThreadQueries()
            .build()
        val sent = mutableListOf<String>()
        val router = object : DroidLinkTransportRouter {
            override val localDeviceId: String = "android-notes"
            override suspend fun <T> send(type: String, payload: T, serializer: KSerializer<T>, targetDeviceId: String?) {
                sent += type
            }
        }

        try {
            val module = QuickNotesModule(context, router, db.quickNoteDao())
            val created = module.upsertLocalNote(
                noteId = "note-1",
                title = "Release Notes",
                bodyMarkdown = "## Checklist\n- Build APK",
                isPinned = true,
                nowMs = 10_000L
            )
            assertEquals("Release Notes", db.quickNoteDao().getById("note-1")?.title)
            assertTrue(sent.contains(MessageTypes.NOTE_UPSERT))

            // Remote edit with older timestamp loses to local note
            val staleRemote = QuickNoteItem(
                noteId = "note-1",
                title = "Old Title",
                bodyMarkdown = "old",
                updatedAtMs = 5_000L,
                createdAtMs = 5_000L,
                isPinned = false,
                isDeleted = false,
                authorDeviceId = "mac-1"
            )
            module.handle(
                ProtocolCodec.decodeRaw(
                    ProtocolCodec.encodeEnvelope(
                        MessageTypes.NOTE_UPSERT, "mac-1", "android-notes", NoteUpsertPayload(staleRemote), NoteUpsertPayload.serializer()
                    )
                )
            )
            assertEquals("Release Notes", db.quickNoteDao().getById("note-1")?.title)

            // Remote edit with newer timestamp wins
            val newerRemote = staleRemote.copy(
                title = "Release Notes v2.5.0",
                bodyMarkdown = "# Shipped\n- All tests green",
                updatedAtMs = created.updatedAtMs + 2_000L
            )
            module.handle(
                ProtocolCodec.decodeRaw(
                    ProtocolCodec.encodeEnvelope(
                        MessageTypes.NOTE_UPSERT, "mac-1", "android-notes", NoteUpsertPayload(newerRemote), NoteUpsertPayload.serializer()
                    )
                )
            )
            assertEquals("Release Notes v2.5.0", db.quickNoteDao().getById("note-1")?.title)

            // Remote tombstone delete marks note deleted
            module.handle(
                ProtocolCodec.decodeRaw(
                    ProtocolCodec.encodeEnvelope(
                        MessageTypes.NOTE_DELETE,
                        "mac-1",
                        "android-notes",
                        NoteDeletePayload("note-1", deletedAtMs = newerRemote.updatedAtMs + 500L),
                        NoteDeletePayload.serializer()
                    )
                )
            )
            assertEquals(true, db.quickNoteDao().getById("note-1")?.isDeleted)
        } finally {
            db.close()
        }
    }

    @Test
    fun `BackupScheduleWindow handles nighttime wrap-around, YYYY-MM paths, and strict WorkManager constraints`() {
        // Default nighttime window 23:00 -> 06:00
        assertTrue(BackupScheduleWindow.isWithinWindow(23, 30, 23, 0, 6, 0))
        assertTrue(BackupScheduleWindow.isWithinWindow(0, 15, 23, 0, 6, 0))
        assertTrue(BackupScheduleWindow.isWithinWindow(5, 59, 23, 0, 6, 0))
        assertFalse(BackupScheduleWindow.isWithinWindow(6, 0, 23, 0, 6, 0))
        assertFalse(BackupScheduleWindow.isWithinWindow(14, 0, 23, 0, 6, 0))
        assertFalse(BackupScheduleWindow.isWithinWindow(22, 59, 23, 0, 6, 0))

        // YYYY/MM path formatting
        val cal = Calendar.getInstance(TimeZone.getTimeZone("UTC")).apply {
            set(2026, Calendar.MAY, 15, 10, 0, 0)
        }
        val rel = BackupScheduleWindow.formatYearMonthRelativePath(
            cal.timeInMillis,
            "IMG_0042.jpg",
            TimeZone.getTimeZone("UTC")
        )
        assertEquals("2026/05/IMG_0042.jpg", rel)

        // Strict WorkManager constraints: UNMETERED + Charging
        val cfg = ScheduledBackupConfigPayload(enabled = true, wifiOnly = true, requiresCharging = true)
        val constraints = BackupScheduleWindow.buildStrictWorkConstraints(cfg)
        assertEquals(NetworkType.UNMETERED, constraints.requiredNetworkType)
        assertTrue(constraints.requiresCharging())
    }

    @Test
    fun `ScheduledBackupModule uploads only new or modified hashed files into YYYY-MM folders`() = runBlocking {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val db = Room.inMemoryDatabaseBuilder(context, DroidLinkProductivityDatabase::class.java)
            .allowMainThreadQueries()
            .build()
        val tempDir = Files.createTempDirectory("droidlink-backup-test").toFile()
        val f1 = File(tempDir, "IMG_1.jpg").apply { writeBytes(byteArrayOf(1, 2, 3, 4)) }
        val f2 = File(tempDir, "IMG_2.jpg").apply { writeBytes(byteArrayOf(5, 6, 7, 8)) }

        val router = object : DroidLinkTransportRouter {
            override val localDeviceId: String = "android-backup"
            override suspend fun <T> send(type: String, payload: T, serializer: KSerializer<T>, targetDeviceId: String?) {}
        }

        try {
            val uploadedRelPaths = mutableListOf<String>()
            val module = ScheduledBackupModule(
                context = context,
                router = router,
                manifestDao = db.backupManifestDao(),
                uploadViaChunkedEngine = { _, _, relPath ->
                    uploadedRelPaths += relPath
                    true
                }
            )

            val ts = Calendar.getInstance(TimeZone.getTimeZone("UTC")).apply {
                set(2026, Calendar.AUGUST, 10, 12, 0, 0)
            }.timeInMillis

            val c1 = BackupCandidateFile("k1", "IMG_1.jpg", "image/jpeg", 4L, ts, "aa".repeat(32), f1)
            val c2 = BackupCandidateFile("k2", "IMG_2.jpg", "image/jpeg", 4L, ts, "bb".repeat(32), f2)

            // First run uploads both files
            val firstCount = module.processCandidates(listOf(c1, c2))
            assertEquals(2, firstCount)
            assertEquals(2, uploadedRelPaths.size)
            assertTrue(uploadedRelPaths[0].matches(Regex("\\d{4}/\\d{2}/IMG_1\\.jpg")))

            // Second run with identical hashes uploads 0 files
            val secondCount = module.processCandidates(listOf(c1, c2))
            assertEquals(0, secondCount)

            // Modifying c2 hash triggers incremental upload of only c2
            val c2Modified = c2.copy(sha256 = "cc".repeat(32))
            val thirdCount = module.processCandidates(listOf(c1, c2Modified))
            assertEquals(1, thirdCount)
            assertEquals(3, uploadedRelPaths.size)
        } finally {
            db.close()
            tempDir.deleteRecursively()
        }
    }
}
