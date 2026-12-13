package com.droidlink.app

import android.content.Context
import android.os.BatteryManager
import androidx.test.core.app.ApplicationProvider
import com.droidlink.app.control.FindMyMacBridge
import com.droidlink.app.control.FindMyMacModule
import com.droidlink.app.protocol.DroidLinkTransportRouter
import com.droidlink.app.protocol.FindMacAckPayload
import com.droidlink.app.protocol.FindMacStopPayload
import com.droidlink.app.protocol.MessageTypes
import com.droidlink.app.protocol.ProtocolCodec
import com.droidlink.app.protocol.StorageStatusPayload
import com.droidlink.app.protocol.StorageStatusRequestPayload
import com.droidlink.app.system.LowBatteryCycleMonitor
import com.droidlink.app.system.SystemSyncModule
import com.droidlink.app.widget.DroidLinkWidgetSnapshot
import com.droidlink.app.widget.DroidLinkWidgetStateStore
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.KSerializer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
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
class Phase3BatteryStorageAndFindMacTest {

    @Test
    fun `LowBatteryCycleMonitor throttles alerts once per discharge cycle and resets on charge or recovery`() {
        val monitor = LowBatteryCycleMonitor(initialThresholdPercent = 15)

        // Above threshold -> no alert
        assertNull(monitor.evaluate(levelPercent = 20, isCharging = false, temperatureC = 31.0, nowMs = 1000L))

        // Drops to 15% while discharging -> fires alert
        val firstAlert = monitor.evaluate(levelPercent = 15, isCharging = false, temperatureC = 32.0, nowMs = 2000L)
        assertNotNull(firstAlert)
        assertEquals(15, firstAlert!!.levelPercent)
        assertEquals(15, firstAlert.thresholdPercent)
        assertFalse(firstAlert.isCharging)

        // Drops further to 12% in same discharge cycle -> throttled (null)
        assertNull(monitor.evaluate(levelPercent = 12, isCharging = false, temperatureC = 32.5, nowMs = 3000L))

        // Plugged into charger -> resets cycle
        assertNull(monitor.evaluate(levelPercent = 14, isCharging = true, temperatureC = 33.0, nowMs = 4000L))

        // Unplugged again below threshold -> fires new cycle alert with new cycleId
        val secondAlert = monitor.evaluate(levelPercent = 13, isCharging = false, temperatureC = 33.0, nowMs = 5000L)
        assertNotNull(secondAlert)
        assertNotEquals(firstAlert.cycleId, secondAlert!!.cycleId)

        // Custom threshold change works
        monitor.setThreshold(25)
        assertEquals(25, monitor.thresholdPercent)
    }

    @Test
    fun `SystemSyncModule maps battery health and serves StorageStatusRequest`() = runBlocking {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val sent = mutableListOf<Pair<String, String>>()
        val router = object : DroidLinkTransportRouter {
            override val localDeviceId: String = "android-sys"
            override suspend fun <T> send(type: String, payload: T, serializer: KSerializer<T>, targetDeviceId: String?) {
                sent += type to ProtocolCodec.encodeEnvelope(type, localDeviceId, targetDeviceId, payload, serializer)
            }
        }

        assertEquals("good", SystemSyncModule.mapBatteryHealth(BatteryManager.BATTERY_HEALTH_GOOD))
        assertEquals("overheat", SystemSyncModule.mapBatteryHealth(BatteryManager.BATTERY_HEALTH_OVERHEAT))
        assertEquals("cold", SystemSyncModule.mapBatteryHealth(BatteryManager.BATTERY_HEALTH_COLD))
        assertEquals("dead", SystemSyncModule.mapBatteryHealth(BatteryManager.BATTERY_HEALTH_DEAD))

        val module = SystemSyncModule(context, router)
        val req = ProtocolCodec.encodeEnvelope(
            type = MessageTypes.STORAGE_STATUS_REQUEST,
            deviceId = "mac-1",
            targetDeviceId = "android-sys",
            payload = StorageStatusRequestPayload(includeMediaEstimate = false),
            serializer = StorageStatusRequestPayload.serializer()
        )
        module.handle(ProtocolCodec.decodeRaw(req))

        val respJson = sent.last { it.first == MessageTypes.STORAGE_STATUS_RESPONSE }.second
        val resp = ProtocolCodec.decodePayload(ProtocolCodec.decodeRaw(respJson), StorageStatusPayload.serializer())
        assertTrue(resp.internalTotalBytes >= 0L)
        assertTrue(resp.internalUsedBytes >= 0L)
        assertEquals(15, resp.lowBatteryThresholdPercent)
    }

    @Test
    fun `FindMyMacModule updates state across ring, ack, and dismissal and bridges widget actions`() = runBlocking {
        val sentTypes = mutableListOf<String>()
        val router = object : DroidLinkTransportRouter {
            override val localDeviceId: String = "android-find"
            override suspend fun <T> send(type: String, payload: T, serializer: KSerializer<T>, targetDeviceId: String?) {
                sentTypes += type
            }
        }

        val module = FindMyMacModule(router)
        assertFalse(module.state.value.isRinging)

        assertTrue(FindMyMacBridge.ringFromWidget())
        assertTrue(module.state.value.isRinging)

        val ackEnv = ProtocolCodec.encodeEnvelope(
            type = MessageTypes.FIND_MAC_ACK,
            deviceId = "mac-1",
            targetDeviceId = "android-find",
            payload = FindMacAckPayload(ringing = true, previousVolumePercent = 25, wasMuted = true),
            serializer = FindMacAckPayload.serializer()
        )
        module.handle(ProtocolCodec.decodeRaw(ackEnv))
        assertTrue(module.state.value.isRinging)
        assertEquals(25, module.state.value.previousVolumePercent)
        assertEquals(true, module.state.value.wasMuted)

        val stopEnv = ProtocolCodec.encodeEnvelope(
            type = MessageTypes.FIND_MAC_STOP,
            deviceId = "mac-1",
            targetDeviceId = "android-find",
            payload = FindMacStopPayload(reason = "Found on Mac"),
            serializer = FindMacStopPayload.serializer()
        )
        module.handle(ProtocolCodec.decodeRaw(stopEnv))
        assertFalse(module.state.value.isRinging)
        assertEquals("Found on Mac", module.state.value.statusText)
    }

    @Test
    fun `DroidLinkWidgetStateStore persists live Mac connection and battery snapshot`() {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val snapshot = DroidLinkWidgetSnapshot(
            macName = "Studio MacBook Pro",
            isConnected = true,
            transportLabel = "Wi-Fi",
            macBatteryPercent = 87,
            macBatteryCharging = true,
            lastActionStatus = "Connected",
            updatedAtMs = 1750000123L
        )
        DroidLinkWidgetStateStore.write(context, snapshot)
        val restored = DroidLinkWidgetStateStore.read(context)
        assertEquals(snapshot, restored)
    }
}
