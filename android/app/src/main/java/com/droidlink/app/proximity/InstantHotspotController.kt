// Built with DroidLink by Vaibhav Tripathi.
package com.droidlink.app.proximity

import android.Manifest
import android.annotation.SuppressLint
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothGatt
import android.bluetooth.BluetoothGattCharacteristic
import android.bluetooth.BluetoothGattServer
import android.bluetooth.BluetoothGattServerCallback
import android.bluetooth.BluetoothGattService
import android.bluetooth.BluetoothManager
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.wifi.WifiManager
import android.os.BatteryManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.telephony.TelephonyManager
import androidx.annotation.Keep
import androidx.core.content.ContextCompat
import com.droidlink.app.protocol.DroidLinkFeatureModule
import com.droidlink.app.protocol.DroidLinkTransportRouter
import com.droidlink.app.protocol.HotspotRequestPayload
import com.droidlink.app.protocol.HotspotStatusPayload
import com.droidlink.app.protocol.MessageTypes
import com.droidlink.app.protocol.ProtocolCodec
import com.droidlink.app.protocol.RawWireEnvelope
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withTimeoutOrNull
import java.nio.ByteBuffer
import java.nio.charset.StandardCharsets
import java.security.SecureRandom
import java.util.UUID
import javax.crypto.Cipher
import javax.crypto.Mac
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec
import kotlin.coroutines.resume

@Keep
enum class CellularNetworkType(val code: Byte, val label: String) {
    NONE(0, "No Cellular"),
    G3(1, "3G"),
    LTE(2, "LTE"),
    NR_5G(3, "5G"),
    WIFI_BRIDGE(4, "Wi-Fi Bridge");

    companion object {
        fun fromCode(code: Byte): CellularNetworkType =
            entries.firstOrNull { it.code == code } ?: NONE
    }
}

@Keep
data class InstantHotspotTelemetry(
    val networkType: CellularNetworkType,
    val signalBars: Int,
    val batteryPercent: Int,
    val hotspotActive: Boolean,
    val supports5Ghz: Boolean = true,
    val epochSeconds: Long = System.currentTimeMillis() / 1000L
)

@Keep
data class EphemeralHotspotCredentials(
    val ssid: String,
    val passphrase: String,
    val band: String = "5GHz",
    val epochSeconds: Long = System.currentTimeMillis() / 1000L
)

/**
 * `[FEAT-6]` Authenticated AES-256-GCM BLE GATT codec for 1-Click Instant Hotspot.
 *
 * Matches macOS `InstantHotspotBleCodec` byte-for-byte:
 * - Key derivation: `HMAC-SHA256(key = "droidlink-instant-hotspot-v3", msg = DroidLinkBleSpec.deriveSharedProximityKey(fpA, fpB))`
 * - Wire packet: `[version:1 (0x03)][kind:1][nonce:12][ciphertext + 16-byte GCM tag]`
 * - AAD: `[version:1, kind:1]`
 */
object InstantHotspotBleCodec {
    val TELEMETRY_CHAR_UUID: UUID = UUID.fromString("D401D110-7A42-4B9E-8C53-2F1E9D6A4B01")
    val COMMAND_CHAR_UUID: UUID = UUID.fromString("D401D110-7A42-4B9E-8C53-2F1E9D6A4B02")
    val CREDENTIALS_CHAR_UUID: UUID = UUID.fromString("D401D110-7A42-4B9E-8C53-2F1E9D6A4B03")

    const val PACKET_VERSION: Byte = 0x03
    const val KIND_TELEMETRY: Byte = 0x01
    const val KIND_COMMAND: Byte = 0x02
    const val KIND_CREDENTIALS: Byte = 0x03

    private const val KDF_DOMAIN = "droidlink-instant-hotspot-v3"
    private const val NONCE_BYTES = 12
    private const val GCM_TAG_BITS = 128
    private const val GCM_TAG_BYTES = 16
    private const val TELEMETRY_PLAINTEXT_BYTES = 8
    private const val FLAG_HOTSPOT_ACTIVE = 0x01
    private const val FLAG_SUPPORTS_5GHZ = 0x02

    private val secureRandom = SecureRandom()

    fun deriveHotspotCipherKey(localFingerprint: String, peerFingerprint: String): ByteArray {
        val proximityKey = DroidLinkBleSpec.deriveSharedProximityKey(localFingerprint, peerFingerprint)
        val mac = Mac.getInstance("HmacSHA256")
        mac.init(SecretKeySpec(KDF_DOMAIN.toByteArray(StandardCharsets.UTF_8), "HmacSHA256"))
        return mac.doFinal(proximityKey)
    }

    fun encryptTelemetry(
        telemetry: InstantHotspotTelemetry,
        localFingerprint: String,
        peerFingerprint: String,
        nonce: ByteArray? = null
    ): ByteArray {
        var flags = 0
        if (telemetry.hotspotActive) flags = flags or FLAG_HOTSPOT_ACTIVE
        if (telemetry.supports5Ghz) flags = flags or FLAG_SUPPORTS_5GHZ

        val plaintext = ByteBuffer.allocate(TELEMETRY_PLAINTEXT_BYTES)
            .put(telemetry.networkType.code)
            .put(telemetry.signalBars.coerceIn(0, 4).toByte())
            .put(telemetry.batteryPercent.coerceIn(0, 100).toByte())
            .put(flags.toByte())
            .putInt(telemetry.epochSeconds.toInt())
            .array()

        return seal(
            kind = KIND_TELEMETRY,
            plaintext = plaintext,
            key = deriveHotspotCipherKey(localFingerprint, peerFingerprint),
            nonce = nonce
        )
    }

    fun decryptTelemetry(
        packet: ByteArray,
        localFingerprint: String,
        peerFingerprint: String
    ): InstantHotspotTelemetry? {
        val plaintext = open(
            packet = packet,
            expectedKind = KIND_TELEMETRY,
            key = deriveHotspotCipherKey(localFingerprint, peerFingerprint)
        ) ?: return null
        if (plaintext.size != TELEMETRY_PLAINTEXT_BYTES) return null

        val bb = ByteBuffer.wrap(plaintext)
        val netCode = bb.get()
        val bars = bb.get().toInt() and 0xFF
        val battery = bb.get().toInt() and 0xFF
        val flags = bb.get().toInt() and 0xFF
        val epochSec = bb.int.toLong() and 0xFFFF_FFFFL

        return InstantHotspotTelemetry(
            networkType = CellularNetworkType.fromCode(netCode),
            signalBars = bars.coerceIn(0, 4),
            batteryPercent = battery.coerceIn(0, 100),
            hotspotActive = (flags and FLAG_HOTSPOT_ACTIVE) != 0,
            supports5Ghz = (flags and FLAG_SUPPORTS_5GHZ) != 0,
            epochSeconds = epochSec
        )
    }

    fun encryptCredentials(
        credentials: EphemeralHotspotCredentials,
        localFingerprint: String,
        peerFingerprint: String,
        nonce: ByteArray? = null
    ): ByteArray {
        val ssidBytes = credentials.ssid.toByteArray(StandardCharsets.UTF_8)
        val passBytes = credentials.passphrase.toByteArray(StandardCharsets.UTF_8)
        require(ssidBytes.size <= 255 && passBytes.size <= 255) { "SSID or passphrase exceeds 255 bytes" }

        val bandCode: Byte = when {
            credentials.band.contains("6", ignoreCase = true) -> 2
            credentials.band.contains("5", ignoreCase = true) -> 1
            else -> 0
        }

        val plaintext = ByteBuffer.allocate(1 + ssidBytes.size + 1 + passBytes.size + 1 + 4)
            .put(ssidBytes.size.toByte())
            .put(ssidBytes)
            .put(passBytes.size.toByte())
            .put(passBytes)
            .put(bandCode)
            .putInt(credentials.epochSeconds.toInt())
            .array()

        return seal(
            kind = KIND_CREDENTIALS,
            plaintext = plaintext,
            key = deriveHotspotCipherKey(localFingerprint, peerFingerprint),
            nonce = nonce
        )
    }

    fun decryptCredentials(
        packet: ByteArray,
        localFingerprint: String,
        peerFingerprint: String
    ): EphemeralHotspotCredentials? {
        val plaintext = open(
            packet = packet,
            expectedKind = KIND_CREDENTIALS,
            key = deriveHotspotCipherKey(localFingerprint, peerFingerprint)
        ) ?: return null
        if (plaintext.size < 7) return null

        val bb = ByteBuffer.wrap(plaintext)
        val ssidLen = bb.get().toInt() and 0xFF
        if (bb.remaining() < ssidLen + 1 + 1 + 4) return null
        val ssidBytes = ByteArray(ssidLen).also { bb.get(it) }
        val passLen = bb.get().toInt() and 0xFF
        if (bb.remaining() < passLen + 1 + 4) return null
        val passBytes = ByteArray(passLen).also { bb.get(it) }
        val bandCode = bb.get().toInt() and 0xFF
        val epochSec = bb.int.toLong() and 0xFFFF_FFFFL

        val band = when (bandCode) {
            2 -> "6GHz"
            1 -> "5GHz"
            else -> "2.4GHz"
        }
        return EphemeralHotspotCredentials(
            ssid = String(ssidBytes, StandardCharsets.UTF_8),
            passphrase = String(passBytes, StandardCharsets.UTF_8),
            band = band,
            epochSeconds = epochSec
        )
    }

    fun encryptCommand(
        action: String,
        prefer5Ghz: Boolean,
        localFingerprint: String,
        peerFingerprint: String,
        nonce: ByteArray? = null
    ): ByteArray {
        val actionCode: Byte = when (action.lowercase()) {
            "enable" -> 1
            "disable" -> 2
            else -> 0
        }
        val plaintext = byteArrayOf(actionCode, if (prefer5Ghz) 1 else 0)
        return seal(
            kind = KIND_COMMAND,
            plaintext = plaintext,
            key = deriveHotspotCipherKey(localFingerprint, peerFingerprint),
            nonce = nonce
        )
    }

    fun decryptCommand(
        packet: ByteArray,
        localFingerprint: String,
        peerFingerprint: String
    ): Pair<String, Boolean>? {
        val plaintext = open(
            packet = packet,
            expectedKind = KIND_COMMAND,
            key = deriveHotspotCipherKey(localFingerprint, peerFingerprint)
        ) ?: return null
        if (plaintext.size < 2) return null
        val action = when (plaintext[0].toInt()) {
            1 -> "enable"
            2 -> "disable"
            else -> "status"
        }
        return action to (plaintext[1].toInt() != 0)
    }

    private fun seal(kind: Byte, plaintext: ByteArray, key: ByteArray, nonce: ByteArray?): ByteArray {
        val iv = nonce?.also {
            require(it.size == NONCE_BYTES) { "GCM nonce must be $NONCE_BYTES bytes" }
        } ?: ByteArray(NONCE_BYTES).also { secureRandom.nextBytes(it) }

        val aad = byteArrayOf(PACKET_VERSION, kind)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(GCM_TAG_BITS, iv))
        cipher.updateAAD(aad)
        val sealed = cipher.doFinal(plaintext)

        return ByteBuffer.allocate(2 + NONCE_BYTES + sealed.size)
            .put(aad)
            .put(iv)
            .put(sealed)
            .array()
    }

    private fun open(packet: ByteArray, expectedKind: Byte, key: ByteArray): ByteArray? {
        if (packet.size < 2 + NONCE_BYTES + GCM_TAG_BYTES) return null
        if (packet[0] != PACKET_VERSION || packet[1] != expectedKind) return null
        val aad = byteArrayOf(packet[0], packet[1])
        val iv = packet.copyOfRange(2, 2 + NONCE_BYTES)
        val ciphertext = packet.copyOfRange(2 + NONCE_BYTES, packet.size)
        return runCatching {
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.DECRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(GCM_TAG_BITS, iv))
            cipher.updateAAD(aad)
            cipher.doFinal(ciphertext)
        }.getOrNull()
    }
}

@Keep
data class InstantHotspotState(
    val active: Boolean = false,
    val ssid: String? = null,
    val band: String? = null,
    val networkType: CellularNetworkType = CellularNetworkType.NONE,
    val batteryPercent: Int = 0,
    val gattServerArmed: Boolean = false,
    val requiresUserPrompt: Boolean = false,
    val lastError: String? = null
)

/**
 * `[FEAT-6]` Android 1-Click BLE Instant Hotspot Controller.
 *
 * - Preserves `[OPT-1]` 0% idle battery: never runs polling timers or background scans;
 *   on-demand BLE GATT telemetry & credential characteristics serve paired Macs strictly on request.
 * - Activates ephemeral `WifiManager.startLocalOnlyHotspot` (returning encrypted SSID/passphrase)
 *   and gracefully reports `requiresUserPrompt = true` when OS/carrier tethering requires user confirmation.
 */
class InstantHotspotController(
    context: Context,
    private val localFingerprintProvider: () -> String,
    private val pairedPeersProvider: () -> List<ProximityPeerCandidate>,
    private val router: DroidLinkTransportRouter,
    private val onRequestBleWindow: ((durationMs: Long) -> Unit)? = null
) : DroidLinkFeatureModule {

    private val appContext = context.applicationContext
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val mainHandler = Handler(Looper.getMainLooper())

    override val handledTypes: Set<String> = setOf(
        MessageTypes.HOTSPOT_REQUEST
    )

    private val _state = MutableStateFlow(InstantHotspotState())
    val state: StateFlow<InstantHotspotState> = _state.asStateFlow()

    private var hotspotReservation: WifiManager.LocalOnlyHotspotReservation? = null
    private var activeCredentials: EphemeralHotspotCredentials? = null
    private var gattServer: BluetoothGattServer? = null
    private var telemetryChar: BluetoothGattCharacteristic? = null
    private var credentialsChar: BluetoothGattCharacteristic? = null

    fun sampleCurrentTelemetry(): InstantHotspotTelemetry {
        val battery = readBatteryPercent()
        val (netType, bars) = readCellularStatus()
        val telemetry = InstantHotspotTelemetry(
            networkType = netType,
            signalBars = bars,
            batteryPercent = battery,
            hotspotActive = hotspotReservation != null,
            supports5Ghz = supports5GhzBand(),
            epochSeconds = System.currentTimeMillis() / 1000L
        )
        _state.value = _state.value.copy(
            networkType = netType,
            batteryPercent = battery,
            active = hotspotReservation != null
        )
        return telemetry
    }

    /**
     * Encrypts on-demand compact cellular + battery telemetry for a paired peer's BLE GATT read.
     */
    fun buildEncryptedTelemetryForPeer(peerFingerprint: String): ByteArray {
        return InstantHotspotBleCodec.encryptTelemetry(
            telemetry = sampleCurrentTelemetry(),
            localFingerprint = localFingerprintProvider(),
            peerFingerprint = peerFingerprint
        )
    }

    /**
     * Arms the on-demand BLE GATT server for paired peers (called only when BLE proximity is active,
     * never while in deep sleep so `[OPT-1]` 0% idle duty-cycling is preserved).
     */
    @SuppressLint("MissingPermission")
    fun armOnDemandGattServer(): Boolean {
        if (gattServer != null) return true
        if (!hasPermission(Manifest.permission.BLUETOOTH_CONNECT)) return false
        val btManager = appContext.getSystemService(Context.BLUETOOTH_SERVICE) as? BluetoothManager ?: return false
        val service = BluetoothGattService(
            DroidLinkBleSpec.SERVICE_UUID,
            BluetoothGattService.SERVICE_TYPE_PRIMARY
        )
        val teleChar = BluetoothGattCharacteristic(
            InstantHotspotBleCodec.TELEMETRY_CHAR_UUID,
            BluetoothGattCharacteristic.PROPERTY_READ or BluetoothGattCharacteristic.PROPERTY_NOTIFY,
            BluetoothGattCharacteristic.PERMISSION_READ
        )
        val cmdChar = BluetoothGattCharacteristic(
            InstantHotspotBleCodec.COMMAND_CHAR_UUID,
            BluetoothGattCharacteristic.PROPERTY_WRITE,
            BluetoothGattCharacteristic.PERMISSION_WRITE
        )
        val credChar = BluetoothGattCharacteristic(
            InstantHotspotBleCodec.CREDENTIALS_CHAR_UUID,
            BluetoothGattCharacteristic.PROPERTY_READ or BluetoothGattCharacteristic.PROPERTY_NOTIFY,
            BluetoothGattCharacteristic.PERMISSION_READ
        )
        service.addCharacteristic(teleChar)
        service.addCharacteristic(cmdChar)
        service.addCharacteristic(credChar)

        val server = runCatching { btManager.openGattServer(appContext, gattCallback) }.getOrNull() ?: return false
        server.addService(service)
        gattServer = server
        telemetryChar = teleChar
        credentialsChar = credChar
        _state.value = _state.value.copy(gattServerArmed = true)
        return true
    }

    @SuppressLint("MissingPermission")
    fun disarmGattServer() {
        runCatching { gattServer?.close() }
        gattServer = null
        telemetryChar = null
        credentialsChar = null
        _state.value = _state.value.copy(gattServerArmed = false)
    }

    fun stopAll() {
        disableLocalOnlyHotspot()
        disarmGattServer()
    }

    override suspend fun handle(envelope: RawWireEnvelope) {
        if (envelope.type != MessageTypes.HOTSPOT_REQUEST) return
        val req = ProtocolCodec.decodePayload(envelope, HotspotRequestPayload.serializer())
        val status = handleHotspotRequest(req, requesterDeviceId = envelope.deviceId)
        runCatching {
            router.send(
                type = MessageTypes.HOTSPOT_STATUS,
                payload = status,
                serializer = HotspotStatusPayload.serializer(),
                targetDeviceId = envelope.deviceId
            )
        }
    }

    suspend fun handleHotspotRequest(
        req: HotspotRequestPayload,
        requesterDeviceId: String
    ): HotspotStatusPayload {
        val telemetry = sampleCurrentTelemetry()
        return when (req.action.lowercase()) {
            "enable" -> {
                onRequestBleWindow?.invoke(15_000L)
                enableLocalOnlyHotspot(req.requestId, telemetry)
            }
            "disable" -> {
                disableLocalOnlyHotspot()
                HotspotStatusPayload(
                    requestId = req.requestId,
                    enabled = false,
                    batteryPercent = telemetry.batteryPercent,
                    cellularSignalBars = telemetry.signalBars
                )
            }
            else -> {
                val creds = activeCredentials
                HotspotStatusPayload(
                    requestId = req.requestId,
                    enabled = creds != null,
                    ssid = creds?.ssid,
                    passphrase = creds?.passphrase,
                    band = creds?.band,
                    batteryPercent = telemetry.batteryPercent,
                    cellularSignalBars = telemetry.signalBars
                )
            }
        }
    }

    @SuppressLint("MissingPermission")
    private suspend fun enableLocalOnlyHotspot(
        requestId: String,
        telemetry: InstantHotspotTelemetry
    ): HotspotStatusPayload {
        activeCredentials?.let { existing ->
            return HotspotStatusPayload(
                requestId = requestId,
                enabled = true,
                ssid = existing.ssid,
                passphrase = existing.passphrase,
                band = existing.band,
                batteryPercent = telemetry.batteryPercent,
                cellularSignalBars = telemetry.signalBars
            )
        }

        val wifiManager = appContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
            ?: return HotspotStatusPayload(
                requestId = requestId,
                enabled = false,
                batteryPercent = telemetry.batteryPercent,
                cellularSignalBars = telemetry.signalBars,
                requiresUserPrompt = true,
                errorMessage = "Wi-Fi hardware unavailable on device"
            )

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            !hasPermission(Manifest.permission.NEARBY_WIFI_DEVICES)
        ) {
            _state.value = _state.value.copy(
                active = false,
                requiresUserPrompt = true,
                lastError = "Grant Nearby Wi-Fi Devices permission to enable Instant Hotspot."
            )
            return HotspotStatusPayload(
                requestId = requestId,
                enabled = false,
                batteryPercent = telemetry.batteryPercent,
                cellularSignalBars = telemetry.signalBars,
                requiresUserPrompt = true,
                errorMessage = "Nearby Wi-Fi Devices permission required on Android"
            )
        }

        val result = withTimeoutOrNull(8_000L) {
            suspendCancellableCoroutine<HotspotStatusPayload> { cont ->
                try {
                    wifiManager.startLocalOnlyHotspot(
                        object : WifiManager.LocalOnlyHotspotCallback() {
                            override fun onStarted(reservation: WifiManager.LocalOnlyHotspotReservation) {
                                hotspotReservation = reservation
                                val softAp = reservation.softApConfiguration
                                val ssid = softAp.wifiSsid?.bytes
                                    ?.let { String(it, StandardCharsets.UTF_8) }
                                    ?.trim('"')
                                    ?.takeIf { it.isNotBlank() }
                                    ?: "DroidLink-Hotspot"
                                val passphrase = softAp.passphrase.orEmpty()
                                val band = if (supports5GhzBand()) "5GHz" else "2.4GHz"
                                val creds = EphemeralHotspotCredentials(
                                    ssid = ssid,
                                    passphrase = passphrase,
                                    band = band
                                )
                                activeCredentials = creds
                                _state.value = _state.value.copy(
                                    active = true,
                                    ssid = ssid,
                                    band = band,
                                    requiresUserPrompt = false,
                                    lastError = null
                                )
                                if (cont.isActive) {
                                    cont.resume(
                                        HotspotStatusPayload(
                                            requestId = requestId,
                                            enabled = true,
                                            ssid = ssid,
                                            passphrase = passphrase,
                                            band = band,
                                            batteryPercent = telemetry.batteryPercent,
                                            cellularSignalBars = telemetry.signalBars
                                        )
                                    )
                                }
                            }

                            override fun onStopped() {
                                activeCredentials = null
                                hotspotReservation = null
                                _state.value = _state.value.copy(active = false, ssid = null)
                            }

                            override fun onFailed(reason: Int) {
                                val msg = when (reason) {
                                    ERROR_NO_CHANNEL -> "No free Wi-Fi hotspot channel available."
                                    ERROR_INCOMPATIBLE_MODE -> "Turn off conflicting Wi-Fi tethering or enable Personal Hotspot manually."
                                    ERROR_TETHERING_DISALLOWED -> "Hotspot tethering is restricted by device policy."
                                    else -> "LocalOnlyHotspot failed (code $reason)."
                                }
                                _state.value = _state.value.copy(
                                    active = false,
                                    requiresUserPrompt = true,
                                    lastError = msg
                                )
                                if (cont.isActive) {
                                    cont.resume(
                                        HotspotStatusPayload(
                                            requestId = requestId,
                                            enabled = false,
                                            batteryPercent = telemetry.batteryPercent,
                                            cellularSignalBars = telemetry.signalBars,
                                            requiresUserPrompt = true,
                                            errorMessage = msg
                                        )
                                    )
                                }
                            }
                        },
                        mainHandler
                    )
                } catch (e: SecurityException) {
                    _state.value = _state.value.copy(
                        active = false,
                        requiresUserPrompt = true,
                        lastError = e.message ?: "Permission denied for LocalOnlyHotspot"
                    )
                    if (cont.isActive) {
                        cont.resume(
                            HotspotStatusPayload(
                                requestId = requestId,
                                enabled = false,
                                batteryPercent = telemetry.batteryPercent,
                                cellularSignalBars = telemetry.signalBars,
                                requiresUserPrompt = true,
                                errorMessage = e.message ?: "Location/Nearby Wi-Fi permission required"
                            )
                        )
                    }
                } catch (e: IllegalStateException) {
                    _state.value = _state.value.copy(
                        active = false,
                        requiresUserPrompt = true,
                        lastError = e.message ?: "Hotspot already active in system settings"
                    )
                    if (cont.isActive) {
                        cont.resume(
                            HotspotStatusPayload(
                                requestId = requestId,
                                enabled = false,
                                batteryPercent = telemetry.batteryPercent,
                                cellularSignalBars = telemetry.signalBars,
                                requiresUserPrompt = true,
                                errorMessage = e.message ?: "System hotspot already active"
                            )
                        )
                    }
                }
            }
        }

        return result ?: HotspotStatusPayload(
            requestId = requestId,
            enabled = false,
            batteryPercent = telemetry.batteryPercent,
            cellularSignalBars = telemetry.signalBars,
            requiresUserPrompt = true,
            errorMessage = "Timed out waiting for Android LocalOnlyHotspot activation"
        )
    }

    fun disableLocalOnlyHotspot() {
        runCatching { hotspotReservation?.close() }
        hotspotReservation = null
        activeCredentials = null
        _state.value = _state.value.copy(active = false, ssid = null, band = null)
    }

    @SuppressLint("MissingPermission")
    private val gattCallback = object : BluetoothGattServerCallback() {
        override fun onCharacteristicReadRequest(
            device: BluetoothDevice,
            requestId: Int,
            offset: Int,
            characteristic: BluetoothGattCharacteristic
        ) {
            val peer = pairedPeersProvider().firstOrNull()
            if (peer == null) {
                gattServer?.sendResponse(device, requestId, BluetoothGatt.GATT_INSUFFICIENT_AUTHENTICATION, 0, null)
                return
            }
            val payload = when (characteristic.uuid) {
                InstantHotspotBleCodec.TELEMETRY_CHAR_UUID -> {
                    buildEncryptedTelemetryForPeer(peer.certFingerprint)
                }
                InstantHotspotBleCodec.CREDENTIALS_CHAR_UUID -> {
                    val creds = activeCredentials
                    if (creds == null) {
                        gattServer?.sendResponse(device, requestId, BluetoothGatt.GATT_REQUEST_NOT_SUPPORTED, 0, null)
                        return
                    }
                    InstantHotspotBleCodec.encryptCredentials(
                        credentials = creds,
                        localFingerprint = localFingerprintProvider(),
                        peerFingerprint = peer.certFingerprint
                    )
                }
                else -> {
                    gattServer?.sendResponse(device, requestId, BluetoothGatt.GATT_REQUEST_NOT_SUPPORTED, 0, null)
                    return
                }
            }
            val slice = if (offset >= payload.size) ByteArray(0) else payload.copyOfRange(offset, payload.size)
            gattServer?.sendResponse(device, requestId, BluetoothGatt.GATT_SUCCESS, offset, slice)
        }

        override fun onCharacteristicWriteRequest(
            device: BluetoothDevice,
            requestId: Int,
            characteristic: BluetoothGattCharacteristic,
            preparedWrite: Boolean,
            responseNeeded: Boolean,
            offset: Int,
            value: ByteArray?
        ) {
            if (characteristic.uuid != InstantHotspotBleCodec.COMMAND_CHAR_UUID || value == null) {
                if (responseNeeded) {
                    gattServer?.sendResponse(device, requestId, BluetoothGatt.GATT_INVALID_ATTRIBUTE_LENGTH, 0, null)
                }
                return
            }
            val localFp = localFingerprintProvider()
            val matched = pairedPeersProvider().firstNotNullOfOrNull { peer ->
                InstantHotspotBleCodec.decryptCommand(value, localFp, peer.certFingerprint)?.let { peer to it }
            }
            if (matched == null) {
                if (responseNeeded) {
                    gattServer?.sendResponse(device, requestId, BluetoothGatt.GATT_INSUFFICIENT_AUTHENTICATION, 0, null)
                }
                return
            }
            if (responseNeeded) {
                gattServer?.sendResponse(device, requestId, BluetoothGatt.GATT_SUCCESS, 0, null)
            }
            val (peer, cmd) = matched
            scope.launch {
                val status = handleHotspotRequest(
                    HotspotRequestPayload(action = cmd.first, prefer5Ghz = cmd.second),
                    requesterDeviceId = peer.deviceId
                )
                val creds = activeCredentials
                val credChar = credentialsChar
                if (status.enabled && creds != null && credChar != null && hasPermission(Manifest.permission.BLUETOOTH_CONNECT)) {
                    val encrypted = InstantHotspotBleCodec.encryptCredentials(creds, localFp, peer.certFingerprint)
                    runCatching {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                            gattServer?.notifyCharacteristicChanged(device, credChar, false, encrypted)
                        } else {
                            @Suppress("DEPRECATION")
                            credChar.value = encrypted
                            @Suppress("DEPRECATION")
                            gattServer?.notifyCharacteristicChanged(device, credChar, false)
                        }
                    }
                }
            }
        }
    }

    private fun readBatteryPercent(): Int {
        val intent = runCatching {
            appContext.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
        }.getOrNull() ?: return 0
        val level = intent.getIntExtra(BatteryManager.EXTRA_LEVEL, -1)
        val scale = intent.getIntExtra(BatteryManager.EXTRA_SCALE, 100)
        if (level < 0 || scale <= 0) return 0
        return ((level * 100f) / scale).toInt().coerceIn(0, 100)
    }

    @SuppressLint("MissingPermission")
    private fun readCellularStatus(): Pair<CellularNetworkType, Int> {
        val cm = appContext.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
        val caps = cm?.getNetworkCapabilities(cm.activeNetwork)
        val hasCellular = caps?.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) == true
        val hasWifi = caps?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) == true

        val tm = appContext.getSystemService(Context.TELEPHONY_SERVICE) as? TelephonyManager
        val bars = runCatching { tm?.signalStrength?.level?.coerceIn(0, 4) }.getOrNull()
            ?: if (hasCellular) 3 else 0

        if (!hasCellular) {
            return if (hasWifi) CellularNetworkType.WIFI_BRIDGE to 4 else CellularNetworkType.NONE to 0
        }

        val dataType = if (hasPermission(Manifest.permission.READ_PHONE_STATE)) {
            runCatching { tm?.dataNetworkType }.getOrNull() ?: TelephonyManager.NETWORK_TYPE_UNKNOWN
        } else {
            TelephonyManager.NETWORK_TYPE_UNKNOWN
        }
        val netType = when (dataType) {
            TelephonyManager.NETWORK_TYPE_NR -> CellularNetworkType.NR_5G
            TelephonyManager.NETWORK_TYPE_LTE -> CellularNetworkType.LTE
            TelephonyManager.NETWORK_TYPE_UMTS,
            TelephonyManager.NETWORK_TYPE_HSDPA,
            TelephonyManager.NETWORK_TYPE_HSUPA,
            TelephonyManager.NETWORK_TYPE_HSPA,
            TelephonyManager.NETWORK_TYPE_HSPAP -> CellularNetworkType.G3
            else -> CellularNetworkType.LTE
        }
        return netType to bars
    }

    private fun supports5GhzBand(): Boolean {
        val wm = appContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager ?: return false
        return runCatching { wm.is5GHzBandSupported }.getOrDefault(false)
    }

    private fun hasPermission(permission: String): Boolean =
        ContextCompat.checkSelfPermission(appContext, permission) == PackageManager.PERMISSION_GRANTED
}
