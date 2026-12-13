package com.droidlink.app

import android.content.Context
import androidx.room.Room
import androidx.test.core.app.ApplicationProvider
import com.droidlink.app.communication.NotificationActionClassifier
import com.droidlink.app.communication.NotificationSyncModule
import com.droidlink.app.productivity.db.DroidLinkProductivityDatabase
import com.droidlink.app.protocol.BackupManifestEntryPayload
import com.droidlink.app.protocol.CallDialPayload
import com.droidlink.app.protocol.CallDialResultPayload
import com.droidlink.app.protocol.CallHistoryEntry
import com.droidlink.app.protocol.CallHistoryResponsePayload
import com.droidlink.app.protocol.ClipboardFileHandlePayload
import com.droidlink.app.protocol.ClipboardPinnedSyncPayload
import com.droidlink.app.protocol.DndSyncConfigPayload
import com.droidlink.app.protocol.DroidLinkPorts
import com.droidlink.app.protocol.DroidLinkTransportRouter
import com.droidlink.app.protocol.FindMacAckPayload
import com.droidlink.app.protocol.FindMacRingPayload
import com.droidlink.app.protocol.InstalledAppInfo
import com.droidlink.app.protocol.LowBatteryAlertPayload
import com.droidlink.app.protocol.MessageTypes
import com.droidlink.app.protocol.NotificationActionItem
import com.droidlink.app.protocol.NotificationFilterRule
import com.droidlink.app.protocol.NotificationFilterSyncPayload
import com.droidlink.app.protocol.PinnedSnippetItem
import com.droidlink.app.protocol.ProtocolCodec
import com.droidlink.app.protocol.QuickNoteItem
import com.droidlink.app.protocol.ScheduledBackupConfigPayload
import com.droidlink.app.protocol.ScreenshotPushPayload
import com.droidlink.app.protocol.StorageStatusPayload
import com.macconnect.app.protocol.WireProtocol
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

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], application = android.app.Application::class)
@ConscryptMode(ConscryptMode.Mode.OFF)
class Phase3ProtocolAndFilterTest {

    @Test
    fun `Protocol v2 stays pinned at version 2 and round-trips all Phase 3 payloads`() {
        assertEquals(2, DroidLinkPorts.PROTOCOL_VERSION)
        assertEquals(2, WireProtocol.VERSION)
        assertTrue(WireProtocol.Capabilities.defaultV2.contains(WireProtocol.Capabilities.APP_NOTIFICATION_FILTER_V2))
        assertTrue(WireProtocol.Capabilities.defaultV2.contains(WireProtocol.Capabilities.RICH_NOTIFICATION_ACTIONS_V2))
        assertTrue(WireProtocol.Capabilities.defaultV2.contains(WireProtocol.Capabilities.CALL_HISTORY_DIALER_V2))
        assertTrue(WireProtocol.Capabilities.defaultV2.contains(WireProtocol.Capabilities.FIND_MY_MAC_V2))
        assertTrue(WireProtocol.Capabilities.defaultV2.contains(WireProtocol.Capabilities.SCREENSHOT_AUTOPUSH_V2))
        assertTrue(WireProtocol.Capabilities.defaultV2.contains(WireProtocol.Capabilities.QUICK_NOTES_V2))
        assertTrue(WireProtocol.Capabilities.defaultV2.contains(WireProtocol.Capabilities.SCHEDULED_BACKUP_V2))

        fun <T> verifyRoundTrip(type: String, payload: T, serializer: KSerializer<T>) {
            val encoded = ProtocolCodec.encodeEnvelope(type, "android-1", "mac-1", payload, serializer)
            val env = ProtocolCodec.decodeRaw(encoded)
            assertEquals(2, env.v)
            assertEquals(type, env.type)
            val decoded = ProtocolCodec.decodePayload(env, serializer)
            assertEquals(payload, decoded)
        }

        verifyRoundTrip(
            MessageTypes.NOTIFICATION_FILTER_SYNC,
            NotificationFilterSyncPayload(listOf(NotificationFilterRule("com.chat.app", false, 1000L)), false),
            NotificationFilterSyncPayload.serializer()
        )
        verifyRoundTrip(
            MessageTypes.CALL_HISTORY_RESPONSE,
            CallHistoryResponsePayload(
                entries = listOf(CallHistoryEntry("c1", "+15551234567", "Alex", "incoming", 1750000L, 42L)),
                offset = 0,
                limit = 20,
                hasMore = true,
                permissionGranted = true
            ),
            CallHistoryResponsePayload.serializer()
        )
        verifyRoundTrip(
            MessageTypes.CALL_DIAL,
            CallDialPayload("+15551234567", simSlot = 0, confirmed = false),
            CallDialPayload.serializer()
        )
        verifyRoundTrip(
            MessageTypes.CALL_DIAL_RESULT,
            CallDialResultPayload("+15551234567", accepted = true, awaitingConfirmation = true, message = "Awaiting"),
            CallDialResultPayload.serializer()
        )
        verifyRoundTrip(
            MessageTypes.DND_SYNC_CONFIG,
            DndSyncConfigPayload(direction = "phone_to_mac"),
            DndSyncConfigPayload.serializer()
        )
        verifyRoundTrip(
            MessageTypes.STORAGE_STATUS_RESPONSE,
            StorageStatusPayload(
                internalTotalBytes = 128_000_000_000L,
                internalUsedBytes = 64_000_000_000L,
                internalFreeBytes = 64_000_000_000L,
                photosMediaBytes = 12_000_000_000L,
                batteryLevelPercent = 78,
                isCharging = true,
                batteryHealth = "good",
                temperatureC = 32.5,
                lowBatteryThresholdPercent = 15,
                sampledAtMs = 1750000L
            ),
            StorageStatusPayload.serializer()
        )
        verifyRoundTrip(
            MessageTypes.LOW_BATTERY_ALERT,
            LowBatteryAlertPayload(14, 15, false, 34.0, "cycle-1", 1750000L),
            LowBatteryAlertPayload.serializer()
        )
        verifyRoundTrip(
            MessageTypes.CLIPBOARD_PINNED_SYNC,
            ClipboardPinnedSyncPayload(listOf(PinnedSnippetItem("s1", "Address", "123 Main St", 1750000L)), true),
            ClipboardPinnedSyncPayload.serializer()
        )
        verifyRoundTrip(
            MessageTypes.CLIPBOARD_FILE_HANDLE,
            ClipboardFileHandlePayload("h1", "report.pdf", "application/pdf", 2048L, "ab".repeat(32), "macos", 1750000L),
            ClipboardFileHandlePayload.serializer()
        )
        verifyRoundTrip(
            MessageTypes.FIND_MAC_RING,
            FindMacRingPayload(45, true, "Find Mac"),
            FindMacRingPayload.serializer()
        )
        verifyRoundTrip(
            MessageTypes.FIND_MAC_ACK,
            FindMacAckPayload(true, 30, true),
            FindMacAckPayload.serializer()
        )
        verifyRoundTrip(
            MessageTypes.SCREENSHOT_PUSH,
            ScreenshotPushPayload("ss1", "Screenshot_1.png", "image/png", 5000L, 1750000L, "abc", "def", null, true),
            ScreenshotPushPayload.serializer()
        )
        verifyRoundTrip(
            MessageTypes.NOTE_UPSERT,
            com.droidlink.app.protocol.NoteUpsertPayload(
                QuickNoteItem("n1", "Sprint Plan", "# Tasks\n- Ship Phase 3", 1750000L, 1749000L, true, false, "android-1")
            ),
            com.droidlink.app.protocol.NoteUpsertPayload.serializer()
        )
        verifyRoundTrip(
            MessageTypes.SCHEDULED_BACKUP_CONFIG,
            ScheduledBackupConfigPayload(true, 23, 0, 6, 0, true, true, true, true),
            ScheduledBackupConfigPayload.serializer()
        )
        verifyRoundTrip(
            MessageTypes.SCHEDULED_BACKUP_MANIFEST_SYNC,
            com.droidlink.app.protocol.ScheduledBackupManifestSyncPayload(
                entries = listOf(BackupManifestEntryPayload("m1", "IMG.jpg", "2026/05/IMG.jpg", "cd".repeat(32), 4096L, 1750000L, 1750001L)),
                totalBackedUpCount = 1,
                lastRunTimestampMs = 1750001L
            ),
            com.droidlink.app.protocol.ScheduledBackupManifestSyncPayload.serializer()
        )

        val richAction = NotificationActionItem("act-1", "Mark as Read", isReply = false, semanticAction = "mark_read")
        assertEquals("mark_read", richAction.semanticAction)
    }

    @Test
    fun `NotificationActionClassifier classifies RemoteInput reply, mark_read, archive, delete, and custom actions`() {
        assertEquals(NotificationActionClassifier.SEMANTIC_REPLY, NotificationActionClassifier.classify("Quick Reply", hasRemoteInput = true))
        assertEquals(NotificationActionClassifier.SEMANTIC_MARK_READ, NotificationActionClassifier.classify("Mark as Read", hasRemoteInput = false))
        assertEquals(NotificationActionClassifier.SEMANTIC_ARCHIVE, NotificationActionClassifier.classify("Archive email", hasRemoteInput = false))
        assertEquals(NotificationActionClassifier.SEMANTIC_DELETE, NotificationActionClassifier.classify("Delete message", hasRemoteInput = false))
        assertEquals(NotificationActionClassifier.SEMANTIC_CUSTOM, NotificationActionClassifier.classify("Snooze 15m", hasRemoteInput = false))
    }

    @Test
    fun `NotificationSyncModule persists per-app allow and block filters and syncs bidirectionally`() = runBlocking {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val db = Room.inMemoryDatabaseBuilder(context, DroidLinkProductivityDatabase::class.java)
            .allowMainThreadQueries()
            .build()
        val sent = mutableListOf<Pair<String, String>>()
        val router = object : DroidLinkTransportRouter {
            override val localDeviceId: String = "android-test"
            override suspend fun <T> send(type: String, payload: T, serializer: KSerializer<T>, targetDeviceId: String?) {
                sent += type to ProtocolCodec.encodeEnvelope(type, localDeviceId, targetDeviceId, payload, serializer)
            }
        }
        try {
            val module = NotificationSyncModule(context, router, db.notificationFilterDao())
            assertTrue(module.isPackageAllowed("com.whatsapp"))

            // Incoming filter sync from macOS blocks com.promo.spam
            val incoming = ProtocolCodec.encodeEnvelope(
                type = MessageTypes.NOTIFICATION_FILTER_SYNC,
                deviceId = "mac-1",
                targetDeviceId = "android-test",
                payload = NotificationFilterSyncPayload(
                    rules = listOf(
                        NotificationFilterRule("com.promo.spam", allowed = false, updatedAtMs = 2000L),
                        NotificationFilterRule("com.whatsapp", allowed = true, updatedAtMs = 2000L)
                    )
                ),
                serializer = NotificationFilterSyncPayload.serializer()
            )
            module.handle(ProtocolCodec.decodeRaw(incoming))

            assertFalse(module.isPackageAllowed("com.promo.spam"))
            assertTrue(module.isPackageAllowed("com.whatsapp"))
            assertEquals(false, db.notificationFilterDao().getByPackage("com.promo.spam")?.allowed)

            // Verify INSTALLED_APPS_REQUEST responds with InstalledAppsResponsePayload
            val appsReq = ProtocolCodec.encodeEnvelope(
                type = MessageTypes.INSTALLED_APPS_REQUEST,
                deviceId = "mac-1",
                targetDeviceId = "android-test",
                payload = com.droidlink.app.protocol.InstalledAppsRequestPayload(includeIcons = false),
                serializer = com.droidlink.app.protocol.InstalledAppsRequestPayload.serializer()
            )
            module.handle(ProtocolCodec.decodeRaw(appsReq))
            assertTrue(sent.any { it.first == MessageTypes.INSTALLED_APPS_RESPONSE })

            // Verify InstalledAppInfo defaults
            val info = InstalledAppInfo("com.test", "Test", allowed = true)
            assertEquals("com.test", info.packageName)
        } finally {
            db.close()
        }
    }
}
