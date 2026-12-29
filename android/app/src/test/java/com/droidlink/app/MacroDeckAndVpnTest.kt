// Built with DroidLink by Vaibhav Tripathi.
package com.droidlink.app

import android.app.Application
import androidx.test.core.app.ApplicationProvider
import com.droidlink.app.network.MultiNetworkTransportManager
import com.droidlink.app.network.PeerRouteKind
import com.droidlink.app.network.VpnPeerEndpointResolver
import com.droidlink.app.protocol.DroidLinkTransportRouter
import com.droidlink.app.protocol.MacroDeckResultPayload
import com.droidlink.app.protocol.MacroDeckStatePayload
import com.droidlink.app.protocol.MessageTypes
import com.droidlink.app.protocol.NetworkEndpointDescriptor
import com.droidlink.app.protocol.ProtocolCodec
import com.droidlink.app.ui.MacroDeckAllowlist
import com.droidlink.app.ui.MacroDeckValidationResult
import com.droidlink.app.ui.MacroDeckViewModel
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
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
import java.util.UUID

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], application = Application::class)
@ConscryptMode(ConscryptMode.Mode.OFF)
class MacroDeckAndVpnTest {

    private class RecordingRouter : DroidLinkTransportRouter {
        override val localDeviceId: String = "android-batch7c-test"
        val sentMessages = mutableListOf<Pair<String, String>>()

        override suspend fun <T> send(
            type: String,
            payload: T,
            serializer: KSerializer<T>,
            targetDeviceId: String?
        ) {
            val frame = ProtocolCodec.encodeEnvelope(
                type = type,
                deviceId = localDeviceId,
                targetDeviceId = targetDeviceId,
                payload = payload,
                serializer = serializer
            )
            synchronized(sentMessages) {
                sentMessages.add(type to frame)
            }
        }
    }

    @Test
    fun macroDeckAllowlistRejectsArbitraryShellAndMetacharacters() {
        val allowed = setOf("Morning Workspace")

        val shellRes = MacroDeckAllowlist.validate("shell", "rm -rf /", allowed)
        assertTrue(shellRes is MacroDeckValidationResult.Rejected)

        val bashRes = MacroDeckAllowlist.validate("bash -c whoami", null, allowed)
        assertTrue(bashRes is MacroDeckValidationResult.Rejected)

        val injectionRes = MacroDeckAllowlist.validate(
            MacroDeckAllowlist.ACTION_RUN_SHORTCUT,
            "Morning Workspace; touch /tmp/pwn",
            allowed
        )
        assertTrue(injectionRes is MacroDeckValidationResult.Rejected)

        val flagInjectionRes = MacroDeckAllowlist.validate(
            MacroDeckAllowlist.ACTION_RUN_SHORTCUT,
            "--help",
            allowed
        )
        assertTrue(flagInjectionRes is MacroDeckValidationResult.Rejected)

        val unallowlistedRes = MacroDeckAllowlist.validate(
            MacroDeckAllowlist.ACTION_RUN_SHORTCUT,
            "Unauthorized Shortcut",
            allowed
        )
        assertTrue(unallowlistedRes is MacroDeckValidationResult.Rejected)

        val validShortcut = MacroDeckAllowlist.validate(
            MacroDeckAllowlist.ACTION_RUN_SHORTCUT,
            "Morning Workspace",
            allowed
        )
        assertTrue(validShortcut is MacroDeckValidationResult.Allowed)

        val validBuiltIn = MacroDeckAllowlist.validate(
            MacroDeckAllowlist.ACTION_VSCODE_BUILD,
            null,
            allowed
        )
        assertTrue(validBuiltIn is MacroDeckValidationResult.Allowed)
    }

    @Test
    fun macroDeckViewModelSendsTriggerUpdatesLiveBadgesAndPersistsOrder() = runBlocking {
        val context = ApplicationProvider.getApplicationContext<Application>()
        val router = RecordingRouter()
        val prefsName = "test_macro_deck_${UUID.randomUUID()}"
        val vm = MacroDeckViewModel(
            context = context,
            router = router,
            scope = CoroutineScope(SupervisorJob() + Dispatchers.Unconfined),
            prefsName = prefsName
        )

        // Rejected direct trigger sends nothing
        val rejected = vm.triggerDirectAction("exec_shell", "cat /etc/passwd")
        assertTrue(rejected is MacroDeckValidationResult.Rejected)
        assertTrue(router.sentMessages.isEmpty())

        // Valid built-in trigger sends MACRO_DECK_TRIGGER
        val caffeineBtn = vm.uiState.value.items.first { it.button.buttonId == "caffeine" }.button
        val allowed = vm.triggerButton(caffeineBtn)
        assertTrue(allowed is MacroDeckValidationResult.Allowed)
        assertTrue(router.sentMessages.any { it.first == MessageTypes.MACRO_DECK_TRIGGER })

        // Incoming MACRO_DECK_RESULT updates live active badge
        val resultEnvelope = ProtocolCodec.decodeRaw(
            ProtocolCodec.encodeEnvelope(
                type = MessageTypes.MACRO_DECK_RESULT,
                deviceId = "mac-1",
                payload = MacroDeckResultPayload(
                    invocationId = "inv-1",
                    buttonId = "caffeine",
                    success = true,
                    isActive = true,
                    feedbackMessage = "Caffeine Keep Awake ON"
                ),
                serializer = MacroDeckResultPayload.serializer()
            )
        )
        vm.handle(resultEnvelope)

        val updatedCaffeine = vm.uiState.value.items.first { it.button.buttonId == "caffeine" }.button
        assertTrue(updatedCaffeine.isActive)
        assertEquals("AWAKE", updatedCaffeine.badgeText)

        // Reorder and reload persists custom order
        val secondId = vm.uiState.value.items[1].button.buttonId
        vm.moveButtonUp(secondId)
        val reloaded = MacroDeckViewModel(
            context = context,
            router = router,
            scope = CoroutineScope(SupervisorJob() + Dispatchers.Unconfined),
            prefsName = prefsName
        )
        assertEquals(secondId, reloaded.uiState.value.items[0].button.buttonId)

        // Adding unsafe shortcut fails cleanly
        assertFalse(vm.addAllowedShortcut("bad;shortcut"))
        assertTrue(vm.addAllowedShortcut("Daily Standup"))
        assertTrue("Daily Standup" in vm.uiState.value.allowedShortcuts)
    }

    @Test
    fun vpnEndpointResolverPrioritizesDirectRoutesAndEnforcesLanOnlyStrictMode() {
        val endpoints = listOf(
            NetworkEndpointDescriptor(mode = "p2p_ice", host = "198.51.100.77", port = 47921, priority = 40, interfaceName = "stun-udp"),
            NetworkEndpointDescriptor(mode = "mesh_vpn", host = "10.66.0.3", port = 47921, priority = 30, interfaceName = "wg0"),
            NetworkEndpointDescriptor(mode = "mesh_vpn", host = "100.90.14.8", port = 47921, priority = 25, interfaceName = "tun0"),
            NetworkEndpointDescriptor(mode = "wifi_lan", host = "192.168.1.24", port = 47921, priority = 20, interfaceName = "wlan0"),
            NetworkEndpointDescriptor(mode = "usb_tethering", host = "192.168.42.129", port = 47921, priority = 10, interfaceName = "rndis0"),
            NetworkEndpointDescriptor(mode = "p2p_ice", host = "relay.ngrok-free.app", port = 443, priority = 50, interfaceName = "cloud")
        )

        // LAN-Only Strict Mode OFF -> USB -> LAN -> Tailscale -> WireGuard -> Direct P2P (zero cloud relays)
        val permissive = VpnPeerEndpointResolver.resolvePrioritizedEndpoints(
            endpoints = endpoints,
            lanOnlyStrictMode = false
        )
        assertEquals(
            listOf("192.168.42.129", "192.168.1.24", "100.90.14.8", "10.66.0.3", "198.51.100.77"),
            permissive.map { it.host }
        )
        assertEquals(PeerRouteKind.USB_TETHERING, permissive[0].kind)
        assertEquals(PeerRouteKind.LOCAL_LAN, permissive[1].kind)
        assertEquals(PeerRouteKind.MESH_VPN_TAILSCALE, permissive[2].kind)
        assertEquals(PeerRouteKind.MESH_VPN_WIREGUARD, permissive[3].kind)
        assertEquals(PeerRouteKind.DIRECT_P2P, permissive[4].kind)

        // LAN-Only Strict Mode ON -> strictly USB and RFC1918 LAN only
        val strict = VpnPeerEndpointResolver.resolvePrioritizedEndpoints(
            endpoints = endpoints,
            lanOnlyStrictMode = true
        )
        assertEquals(listOf("192.168.42.129", "192.168.1.24"), strict.map { it.host })

        // Verify MultiNetworkTransportManager.rankCandidateHosts respects strict mode
        val strictRanked = MultiNetworkTransportManager.rankCandidateHosts(
            peerEndpoints = endpoints,
            fallbackHosts = listOf("203.0.113.99", "192.168.1.99"),
            lanOnlyStrictMode = true
        )
        assertEquals(listOf("192.168.42.129", "192.168.1.24", "192.168.1.99"), strictRanked)
        assertFalse(strictRanked.contains("100.90.14.8"))
        assertFalse(strictRanked.contains("10.66.0.3"))
        assertFalse(strictRanked.contains("203.0.113.99"))
    }
}
