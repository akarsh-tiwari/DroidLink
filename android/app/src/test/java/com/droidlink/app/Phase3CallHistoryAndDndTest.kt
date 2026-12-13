package com.droidlink.app

import android.content.Context
import android.provider.CallLog
import androidx.test.core.app.ApplicationProvider
import com.droidlink.app.communication.SmsAndCallModule
import com.droidlink.app.protocol.CallDialPayload
import com.droidlink.app.protocol.CallDialResultPayload
import com.droidlink.app.protocol.CallHistoryRequestPayload
import com.droidlink.app.protocol.CallHistoryResponsePayload
import com.droidlink.app.protocol.DndSetPayload
import com.droidlink.app.protocol.DndSyncConfigPayload
import com.droidlink.app.protocol.DroidLinkTransportRouter
import com.droidlink.app.protocol.MessageTypes
import com.droidlink.app.protocol.ProtocolCodec
import com.droidlink.app.system.DndSyncDirection
import com.droidlink.app.system.SystemSyncModule
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.KSerializer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.ConscryptMode

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], application = android.app.Application::class)
@ConscryptMode(ConscryptMode.Mode.OFF)
class Phase3CallHistoryAndDndTest {

    @Test
    fun `SmsAndCallModule maps CallLog types, handles missing permissions gracefully, and enforces dial confirmation`() = runBlocking {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val sent = mutableListOf<Pair<String, String>>()
        val router = object : DroidLinkTransportRouter {
            override val localDeviceId: String = "android-dial"
            override suspend fun <T> send(type: String, payload: T, serializer: KSerializer<T>, targetDeviceId: String?) {
                sent += type to ProtocolCodec.encodeEnvelope(type, localDeviceId, targetDeviceId, payload, serializer)
            }
        }

        assertEquals("incoming", SmsAndCallModule.mapCallLogType(CallLog.Calls.INCOMING_TYPE))
        assertEquals("outgoing", SmsAndCallModule.mapCallLogType(CallLog.Calls.OUTGOING_TYPE))
        assertEquals("missed", SmsAndCallModule.mapCallLogType(CallLog.Calls.MISSED_TYPE))
        assertEquals("rejected", SmsAndCallModule.mapCallLogType(CallLog.Calls.REJECTED_TYPE))

        val module = SmsAndCallModule(context, router)

        // Call History request without READ_CALL_LOG permission returns graceful permissionGranted = false
        val historyReq = ProtocolCodec.encodeEnvelope(
            type = MessageTypes.CALL_HISTORY_REQUEST,
            deviceId = "mac-1",
            targetDeviceId = "android-dial",
            payload = CallHistoryRequestPayload(limit = 25, offset = 0),
            serializer = CallHistoryRequestPayload.serializer()
        )
        module.handle(ProtocolCodec.decodeRaw(historyReq))
        val historyRespJson = sent.last { it.first == MessageTypes.CALL_HISTORY_RESPONSE }.second
        val historyResp = ProtocolCodec.decodePayload(ProtocolCodec.decodeRaw(historyRespJson), CallHistoryResponsePayload.serializer())
        assertFalse(historyResp.permissionGranted)
        assertTrue(historyResp.entries.isEmpty())

        // Require dial confirmation pauses outgoing call and returns awaitingConfirmation = true
        module.setRequireDialConfirmation(true)
        val dialReq = ProtocolCodec.encodeEnvelope(
            type = MessageTypes.CALL_DIAL,
            deviceId = "mac-1",
            targetDeviceId = "android-dial",
            payload = CallDialPayload(phoneNumber = "+15559876543", confirmed = false),
            serializer = CallDialPayload.serializer()
        )
        module.handle(ProtocolCodec.decodeRaw(dialReq))
        assertEquals("+15559876543", module.pendingDialRequest.value)

        val dialResJson = sent.last { it.first == MessageTypes.CALL_DIAL_RESULT }.second
        val dialRes = ProtocolCodec.decodePayload(ProtocolCodec.decodeRaw(dialResJson), CallDialResultPayload.serializer())
        assertFalse(dialRes.accepted)
        assertTrue(dialRes.awaitingConfirmation)

        // Cancel clears pending request
        module.cancelPendingDial()
        assertNull(module.pendingDialRequest.value)
    }

    @Test
    fun `SystemSyncModule enforces DND sync directions cleanly`() = runBlocking {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val sent = mutableListOf<Pair<String, String>>()
        val router = object : DroidLinkTransportRouter {
            override val localDeviceId: String = "android-dnd"
            override suspend fun <T> send(type: String, payload: T, serializer: KSerializer<T>, targetDeviceId: String?) {
                sent += type to ProtocolCodec.encodeEnvelope(type, localDeviceId, targetDeviceId, payload, serializer)
            }
        }

        val module = SystemSyncModule(context, router)
        assertEquals(DndSyncDirection.BIDIRECTIONAL, DndSyncDirection.fromWire("bidirectional"))
        assertEquals(DndSyncDirection.PHONE_TO_MAC, DndSyncDirection.fromWire("phone_to_mac"))
        assertEquals(DndSyncDirection.MAC_TO_PHONE, DndSyncDirection.fromWire("mac_to_phone"))
        assertEquals(DndSyncDirection.OFF, DndSyncDirection.fromWire("off"))

        // Remote config updates direction to PHONE_TO_MAC
        val cfgEnv = ProtocolCodec.encodeEnvelope(
            type = MessageTypes.DND_SYNC_CONFIG,
            deviceId = "mac-1",
            targetDeviceId = "android-dnd",
            payload = DndSyncConfigPayload(direction = "phone_to_mac"),
            serializer = DndSyncConfigPayload.serializer()
        )
        module.handle(ProtocolCodec.decodeRaw(cfgEnv))
        assertEquals(DndSyncDirection.PHONE_TO_MAC, module.dndSyncDirection.value)

        // When direction is PHONE_TO_MAC, incoming DND_SET from Mac is ignored (no DND_STATE response emitted)
        val countBefore = sent.size
        val dndSetEnv = ProtocolCodec.encodeEnvelope(
            type = MessageTypes.DND_SET,
            deviceId = "mac-1",
            targetDeviceId = "android-dnd",
            payload = DndSetPayload(enabled = true, mode = "priority"),
            serializer = DndSetPayload.serializer()
        )
        module.handle(ProtocolCodec.decodeRaw(dndSetEnv))
        assertEquals(countBefore, sent.size)
    }
}
