package com.droidlink.app.proximity

import android.Manifest
import android.annotation.SuppressLint
import android.bluetooth.BluetoothManager
import android.bluetooth.le.AdvertiseCallback
import android.bluetooth.le.AdvertiseData
import android.bluetooth.le.AdvertiseSettings
import android.bluetooth.le.BluetoothLeAdvertiser
import android.bluetooth.le.BluetoothLeScanner
import android.bluetooth.le.ScanCallback
import android.bluetooth.le.ScanFilter
import android.bluetooth.le.ScanResult
import android.bluetooth.le.ScanSettings
import android.content.Context
import android.content.pm.PackageManager
import android.os.ParcelUuid
import androidx.core.content.ContextCompat
import com.droidlink.app.protocol.DroidLinkFeatureModule
import com.droidlink.app.protocol.DroidLinkTransportRouter
import com.droidlink.app.protocol.MessageTypes
import com.droidlink.app.protocol.ProtocolCodec
import com.droidlink.app.protocol.ProximityHandoffConfirmPayload
import com.droidlink.app.protocol.ProximityHandoffIntentPayload
import com.droidlink.app.protocol.ProximityHandoffRejectPayload
import com.droidlink.app.protocol.RawWireEnvelope
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import java.nio.ByteBuffer
import java.nio.charset.StandardCharsets
import java.security.MessageDigest
import java.util.UUID
import javax.crypto.Mac
import javax.crypto.spec.SecretKeySpec

/**
 * Shared BLE Proximity ("Chipkao-Transfer") protocol constants & rotating HMAC-authenticated ephemeral payload codec.
 *
 * Payload format (16 bytes, rotated every 30 seconds):
 *   [version:1 (0x02)][windowId:4 BE][deviceTag:3][hmacSha256Truncated:8]
 *
 * Key derivation:
 *   key = HMAC-SHA256(key = "droidlink-ble-proximity-v2", msg = min(fpA, fpB) + ":" + max(fpA, fpB))
 */
object DroidLinkBleSpec {
    val SERVICE_UUID: UUID = UUID.fromString("D401D110-7A42-4B9E-8C53-2F1E9D6A4B00")
    val PARCEL_SERVICE_UUID: ParcelUuid = ParcelUuid(SERVICE_UUID)
    const val PAYLOAD_VERSION: Byte = 0x02
    const val PAYLOAD_LENGTH_BYTES: Int = 16
    const val ROTATION_WINDOW_SECONDS: Long = 30L
    const val TRIGGER_RSSI_DBM: Double = -52.0
    const val RELEASE_RSSI_DBM: Double = -62.0
    const val TRIGGER_SUSTAIN_MS: Long = 1_500L
    const val RELEASE_SUSTAIN_MS: Long = 2_000L
    const val STALE_TIMEOUT_MS: Long = 3_500L
    const val DISMISS_COOLDOWN_MS: Long = 8_000L

    private const val KDF_DOMAIN = "droidlink-ble-proximity-v2"

    fun deriveSharedProximityKey(fingerprintA: String, fingerprintB: String): ByteArray {
        val a = fingerprintA.trim().uppercase()
        val b = fingerprintB.trim().uppercase()
        val ordered = if (a <= b) "$a:$b" else "$b:$a"
        val mac = Mac.getInstance("HmacSHA256")
        mac.init(SecretKeySpec(KDF_DOMAIN.toByteArray(StandardCharsets.UTF_8), "HmacSHA256"))
        return mac.doFinal(ordered.toByteArray(StandardCharsets.UTF_8))
    }

    fun deviceTagForFingerprint(fingerprint: String): ByteArray {
        val digest = MessageDigest.getInstance("SHA-256")
            .digest(fingerprint.trim().uppercase().toByteArray(StandardCharsets.UTF_8))
        return digest.copyOfRange(0, 3)
    }

    fun generateEphemeralPayload(
        localFingerprint: String,
        peerFingerprint: String,
        epochSeconds: Long = System.currentTimeMillis() / 1000L
    ): ByteArray {
        val key = deriveSharedProximityKey(localFingerprint, peerFingerprint)
        val window = (epochSeconds / ROTATION_WINDOW_SECONDS).toInt()
        val tag = deviceTagForFingerprint(localFingerprint)

        val header = ByteBuffer.allocate(8)
            .put(PAYLOAD_VERSION)
            .putInt(window)
            .put(tag)
            .array()

        val mac = Mac.getInstance("HmacSHA256")
        mac.init(SecretKeySpec(key, "HmacSHA256"))
        val fullTag = mac.doFinal(header)

        return ByteBuffer.allocate(PAYLOAD_LENGTH_BYTES)
            .put(header)
            .put(fullTag, 0, 8)
            .array()
    }

    /**
     * Verifies a received 16-byte rotating ephemeral BLE payload against a candidate paired peer,
     * tolerating ±1 rotation window (±30s clock skew).
     */
    fun verifyEphemeralPayload(
        payload: ByteArray,
        localFingerprint: String,
        candidatePeerFingerprint: String,
        nowEpochSeconds: Long = System.currentTimeMillis() / 1000L
    ): Boolean {
        if (payload.size != PAYLOAD_LENGTH_BYTES) return false
        if (payload[0] != PAYLOAD_VERSION) return false

        val bb = ByteBuffer.wrap(payload)
        bb.get() // version
        val advertisedWindow = bb.int
        val advertisedTag = ByteArray(3).also { bb.get(it) }
        val advertisedMac = ByteArray(8).also { bb.get(it) }

        val currentWindow = (nowEpochSeconds / ROTATION_WINDOW_SECONDS).toInt()
        if (kotlin.math.abs(advertisedWindow - currentWindow) > 1) return false

        val expectedTag = deviceTagForFingerprint(candidatePeerFingerprint)
        if (!expectedTag.contentEquals(advertisedTag)) return false

        val key = deriveSharedProximityKey(localFingerprint, candidatePeerFingerprint)
        val header = payload.copyOfRange(0, 8)
        val mac = Mac.getInstance("HmacSHA256")
        mac.init(SecretKeySpec(key, "HmacSHA256"))
        val expectedMac = mac.doFinal(header).copyOfRange(0, 8)
        return MessageDigest.isEqual(advertisedMac, expectedMac)
    }

    fun toHex(bytes: ByteArray): String = bytes.joinToString("") { "%02X".format(it) }
}

data class ProximityFilterSnapshot(
    val peerId: String,
    val smoothedRssi: Double,
    val isTriggered: Boolean,
    val sustainedAboveMs: Long
)

/**
 * Pure, deterministic RSSI smoothing + hysteresis state machine.
 * Triggers when EMA-smoothed RSSI exceeds [triggerThresholdDbm] (-52 dBm) continuously for [triggerSustainMs] (1.5s),
 * and releases only when RSSI drops below [releaseThresholdDbm] (-62 dBm) for [releaseSustainMs] (2.0s) or times out.
 */
class ProximityRssiFilter(
    private val alpha: Double = 0.35,
    private val triggerThresholdDbm: Double = DroidLinkBleSpec.TRIGGER_RSSI_DBM,
    private val releaseThresholdDbm: Double = DroidLinkBleSpec.RELEASE_RSSI_DBM,
    private val triggerSustainMs: Long = DroidLinkBleSpec.TRIGGER_SUSTAIN_MS,
    private val releaseSustainMs: Long = DroidLinkBleSpec.RELEASE_SUSTAIN_MS,
    private val staleTimeoutMs: Long = DroidLinkBleSpec.STALE_TIMEOUT_MS,
    private val dismissCooldownMs: Long = DroidLinkBleSpec.DISMISS_COOLDOWN_MS
) {
    private data class PeerTrack(
        var smoothedRssi: Double,
        var aboveSinceMs: Long? = null,
        var belowSinceMs: Long? = null,
        var triggered: Boolean = false,
        var lastSeenMs: Long,
        var dismissedUntilMs: Long = 0L
    )

    private val tracks = LinkedHashMap<String, PeerTrack>()

    @Synchronized
    fun onSample(peerId: String, rssiDbm: Int, timestampMs: Long): ProximityFilterSnapshot {
        val clamped = rssiDbm.coerceIn(-110, 0).toDouble()
        val track = tracks[peerId]
        if (track == null) {
            val fresh = PeerTrack(
                smoothedRssi = clamped,
                aboveSinceMs = if (clamped > triggerThresholdDbm) timestampMs else null,
                lastSeenMs = timestampMs
            )
            tracks[peerId] = fresh
            return ProximityFilterSnapshot(peerId, fresh.smoothedRssi, false, 0L)
        }

        track.lastSeenMs = timestampMs
        track.smoothedRssi = alpha * clamped + (1.0 - alpha) * track.smoothedRssi

        if (timestampMs < track.dismissedUntilMs) {
            track.triggered = false
            track.aboveSinceMs = null
            track.belowSinceMs = null
            return ProximityFilterSnapshot(peerId, track.smoothedRssi, false, 0L)
        }

        if (!track.triggered) {
            if (track.smoothedRssi > triggerThresholdDbm) {
                val start = track.aboveSinceMs ?: timestampMs.also { track.aboveSinceMs = it }
                val sustained = (timestampMs - start).coerceAtLeast(0L)
                if (sustained >= triggerSustainMs) {
                    track.triggered = true
                    track.belowSinceMs = null
                }
                return ProximityFilterSnapshot(peerId, track.smoothedRssi, track.triggered, sustained)
            } else {
                track.aboveSinceMs = null
                return ProximityFilterSnapshot(peerId, track.smoothedRssi, false, 0L)
            }
        } else {
            // Hysteresis band: stay triggered between releaseThresholdDbm and triggerThresholdDbm
            if (track.smoothedRssi < releaseThresholdDbm) {
                val belowStart = track.belowSinceMs ?: timestampMs.also { track.belowSinceMs = it }
                if (timestampMs - belowStart >= releaseSustainMs) {
                    track.triggered = false
                    track.aboveSinceMs = null
                    track.belowSinceMs = null
                }
            } else {
                track.belowSinceMs = null
            }
            val sustained = track.aboveSinceMs?.let { (timestampMs - it).coerceAtLeast(0L) } ?: triggerSustainMs
            return ProximityFilterSnapshot(peerId, track.smoothedRssi, track.triggered, sustained)
        }
    }

    @Synchronized
    fun dismiss(peerId: String, nowMs: Long) {
        val track = tracks[peerId] ?: return
        track.triggered = false
        track.aboveSinceMs = null
        track.belowSinceMs = null
        track.dismissedUntilMs = nowMs + dismissCooldownMs
    }

    @Synchronized
    fun pruneStale(nowMs: Long): List<String> {
        val expired = mutableListOf<String>()
        val iter = tracks.entries.iterator()
        while (iter.hasNext()) {
            val (id, t) = iter.next()
            if (nowMs - t.lastSeenMs >= staleTimeoutMs) {
                if (t.triggered) expired.add(id)
                iter.remove()
            }
        }
        return expired
    }

    @Synchronized
    fun reset() {
        tracks.clear()
    }
}

data class ProximityPeerCandidate(
    val deviceId: String,
    val displayName: String,
    val certFingerprint: String
)

data class ProximityHandoffPayloadDescriptor(
    val kind: String, // "file", "photo", "clipboard"
    val summaryTitle: String,
    val itemCount: Int = 1,
    val totalBytes: Long = 0L
)

sealed interface ProximityOverlayState {
    data object Hidden : ProximityOverlayState
    data class NearbyReady(
        val handoffId: String,
        val peerDeviceId: String,
        val peerName: String,
        val smoothedRssiDbm: Int,
        val ephemeralTokenHex: String,
        val payloadTitle: String,
        val incomingFromMac: Boolean = false
    ) : ProximityOverlayState

    data class HandingOff(
        val handoffId: String,
        val peerName: String,
        val payloadTitle: String
    ) : ProximityOverlayState

    data class Completed(
        val peerName: String,
        val message: String
    ) : ProximityOverlayState
}

/**
 * Android BLE Advertiser + Scanner proximity engine for "Chipkao-Transfer".
 * Uses rotating HMAC-SHA256 ephemeral payloads and hands off the active share/clipboard/photo
 * payload over the encrypted Wi-Fi/mTLS channel upon 1-tap confirmation.
 */
class BleProximityEngine(
    context: Context,
    private val localFingerprintProvider: () -> String,
    private val pairedPeersProvider: () -> List<ProximityPeerCandidate>,
    private val activePayloadProvider: () -> ProximityHandoffPayloadDescriptor,
    private val router: DroidLinkTransportRouter,
    private val onExecuteWifiHandoff: (peerDeviceId: String, payloadKind: String) -> Unit
) : DroidLinkFeatureModule {

    private val appContext = context.applicationContext
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val rssiFilter = ProximityRssiFilter()

    override val handledTypes: Set<String> = setOf(
        MessageTypes.PROXIMITY_HANDOFF_INTENT,
        MessageTypes.PROXIMITY_HANDOFF_CONFIRM,
        MessageTypes.PROXIMITY_HANDOFF_REJECT
    )

    private val _overlayState = MutableStateFlow<ProximityOverlayState>(ProximityOverlayState.Hidden)
    val overlayState: StateFlow<ProximityOverlayState> = _overlayState.asStateFlow()

    private val _isBleActive = MutableStateFlow(false)
    val isBleActive: StateFlow<Boolean> = _isBleActive.asStateFlow()

    private val _lastObservedRssi = MutableStateFlow<Int?>(null)
    val lastObservedRssi: StateFlow<Int?> = _lastObservedRssi.asStateFlow()

    /** Optional hook forwarding verified peer RSSI samples to Phase 2 ProximityAutoLockModule. */
    @Volatile
    var onVerifiedPeerRssi: ((peerDeviceId: String, rssiDbm: Int, nowMs: Long) -> Unit)? = null

    private var advertiser: BluetoothLeAdvertiser? = null
    private var scanner: BluetoothLeScanner? = null
    private var rotationJob: Job? = null
    private var pruneJob: Job? = null
    @Volatile private var running = false

    private val advertiseCallback = object : AdvertiseCallback() {}

    private val scanCallback = object : ScanCallback() {
        override fun onScanResult(callbackType: Int, result: ScanResult) {
            val serviceData = result.scanRecord?.getServiceData(DroidLinkBleSpec.PARCEL_SERVICE_UUID) ?: return
            processIncomingAdvertisement(serviceData, result.rssi, System.currentTimeMillis())
        }

        override fun onBatchScanResults(results: MutableList<ScanResult>) {
            val now = System.currentTimeMillis()
            for (r in results) {
                val serviceData = r.scanRecord?.getServiceData(DroidLinkBleSpec.PARCEL_SERVICE_UUID) ?: continue
                processIncomingAdvertisement(serviceData, r.rssi, now)
            }
        }
    }

    @SuppressLint("MissingPermission")
    fun start() {
        if (running) return
        val btManager = appContext.getSystemService(Context.BLUETOOTH_SERVICE) as? BluetoothManager
        val adapter = btManager?.adapter
        if (adapter == null || !adapter.isEnabled) {
            _isBleActive.value = false
            return
        }
        running = true
        _isBleActive.value = true

        if (hasPermission(Manifest.permission.BLUETOOTH_SCAN)) {
            scanner = adapter.bluetoothLeScanner
            val filter = ScanFilter.Builder()
                .setServiceUuid(DroidLinkBleSpec.PARCEL_SERVICE_UUID)
                .build()
            val settings = ScanSettings.Builder()
                .setScanMode(ScanSettings.SCAN_MODE_LOW_LATENCY)
                .build()
            runCatching { scanner?.startScan(listOf(filter), settings, scanCallback) }
        }

        if (hasPermission(Manifest.permission.BLUETOOTH_ADVERTISE)) {
            advertiser = adapter.bluetoothLeAdvertiser
            restartRotatingAdvertisement()
            rotationJob?.cancel()
            rotationJob = scope.launch {
                while (isActive && running) {
                    delay(DroidLinkBleSpec.ROTATION_WINDOW_SECONDS * 1_000L)
                    restartRotatingAdvertisement()
                }
            }
        }

        pruneJob?.cancel()
        pruneJob = scope.launch {
            while (isActive && running) {
                delay(1_000L)
                val expired = rssiFilter.pruneStale(System.currentTimeMillis())
                val cur = _overlayState.value
                if (cur is ProximityOverlayState.NearbyReady && !cur.incomingFromMac && cur.peerDeviceId in expired) {
                    _overlayState.value = ProximityOverlayState.Hidden
                }
            }
        }
    }

    @SuppressLint("MissingPermission")
    fun stop() {
        running = false
        _isBleActive.value = false
        rotationJob?.cancel()
        rotationJob = null
        pruneJob?.cancel()
        pruneJob = null
        if (hasPermission(Manifest.permission.BLUETOOTH_SCAN)) {
            runCatching { scanner?.stopScan(scanCallback) }
        }
        if (hasPermission(Manifest.permission.BLUETOOTH_ADVERTISE)) {
            runCatching { advertiser?.stopAdvertising(advertiseCallback) }
        }
        rssiFilter.reset()
        _overlayState.value = ProximityOverlayState.Hidden
    }

    @SuppressLint("MissingPermission")
    private fun restartRotatingAdvertisement() {
        val adv = advertiser ?: return
        val primaryPeer = pairedPeersProvider().firstOrNull() ?: return
        val payload = DroidLinkBleSpec.generateEphemeralPayload(
            localFingerprint = localFingerprintProvider(),
            peerFingerprint = primaryPeer.certFingerprint
        )
        runCatching { adv.stopAdvertising(advertiseCallback) }

        val settings = AdvertiseSettings.Builder()
            .setAdvertiseMode(AdvertiseSettings.ADVERTISE_MODE_LOW_LATENCY)
            .setTxPowerLevel(AdvertiseSettings.ADVERTISE_TX_POWER_HIGH)
            .setConnectable(false)
            .build()
        val data = AdvertiseData.Builder()
            .addServiceUuid(DroidLinkBleSpec.PARCEL_SERVICE_UUID)
            .addServiceData(DroidLinkBleSpec.PARCEL_SERVICE_UUID, payload)
            .setIncludeDeviceName(false)
            .build()
        runCatching { adv.startAdvertising(settings, data, advertiseCallback) }
    }

    /**
     * Evaluates an observed BLE advertisement packet against paired Macs and updates the RSSI hysteresis filter.
     * Exposed internally for deterministic unit testing.
     */
    fun processIncomingAdvertisement(serviceData: ByteArray, rssiDbm: Int, nowMs: Long) {
        val localFp = localFingerprintProvider()
        val epochSec = nowMs / 1000L
        val matchedPeer = pairedPeersProvider().firstOrNull { peer ->
            DroidLinkBleSpec.verifyEphemeralPayload(serviceData, localFp, peer.certFingerprint, epochSec)
        } ?: return

        _lastObservedRssi.value = rssiDbm
        onVerifiedPeerRssi?.invoke(matchedPeer.deviceId, rssiDbm, nowMs)
        val snapshot = rssiFilter.onSample(matchedPeer.deviceId, rssiDbm, nowMs)
        val cur = _overlayState.value

        if (snapshot.isTriggered) {
            if (cur is ProximityOverlayState.Hidden ||
                (cur is ProximityOverlayState.NearbyReady && cur.peerDeviceId == matchedPeer.deviceId)
            ) {
                val activePayload = activePayloadProvider()
                val handoffId = (cur as? ProximityOverlayState.NearbyReady)?.handoffId ?: UUID.randomUUID().toString()
                _overlayState.value = ProximityOverlayState.NearbyReady(
                    handoffId = handoffId,
                    peerDeviceId = matchedPeer.deviceId,
                    peerName = matchedPeer.displayName,
                    smoothedRssiDbm = snapshot.smoothedRssi.toInt(),
                    ephemeralTokenHex = DroidLinkBleSpec.toHex(serviceData),
                    payloadTitle = activePayload.summaryTitle,
                    incomingFromMac = false
                )
            }
        } else if (cur is ProximityOverlayState.NearbyReady && !cur.incomingFromMac && cur.peerDeviceId == matchedPeer.deviceId) {
            _overlayState.value = ProximityOverlayState.Hidden
        }
    }

    /**
     * 1-Tap user confirmation on the floating Chipkao-Transfer overlay.
     */
    fun confirmOverlayHandoff() {
        val cur = _overlayState.value as? ProximityOverlayState.NearbyReady ?: return
        val descriptor = activePayloadProvider()
        _overlayState.value = ProximityOverlayState.HandingOff(
            handoffId = cur.handoffId,
            peerName = cur.peerName,
            payloadTitle = cur.payloadTitle
        )
        scope.launch {
            if (cur.incomingFromMac) {
                runCatching {
                    router.send(
                        type = MessageTypes.PROXIMITY_HANDOFF_CONFIRM,
                        payload = ProximityHandoffConfirmPayload(
                            handoffId = cur.handoffId,
                            accepted = true
                        ),
                        serializer = ProximityHandoffConfirmPayload.serializer(),
                        targetDeviceId = cur.peerDeviceId
                    )
                }
            } else {
                runCatching {
                    router.send(
                        type = MessageTypes.PROXIMITY_HANDOFF_INTENT,
                        payload = ProximityHandoffIntentPayload(
                            handoffId = cur.handoffId,
                            ephemeralTokenHex = cur.ephemeralTokenHex,
                            rssiDbm = cur.smoothedRssiDbm,
                            payloadKind = descriptor.kind,
                            summaryTitle = descriptor.summaryTitle,
                            itemCount = descriptor.itemCount,
                            totalBytes = descriptor.totalBytes
                        ),
                        serializer = ProximityHandoffIntentPayload.serializer(),
                        targetDeviceId = cur.peerDeviceId
                    )
                }
                onExecuteWifiHandoff(cur.peerDeviceId, descriptor.kind)
            }
            _overlayState.value = ProximityOverlayState.Completed(
                peerName = cur.peerName,
                message = "Handed off ${cur.payloadTitle} over encrypted Wi-Fi"
            )
            rssiFilter.dismiss(cur.peerDeviceId, System.currentTimeMillis())
            delay(2_400L)
            if (_overlayState.value is ProximityOverlayState.Completed) {
                _overlayState.value = ProximityOverlayState.Hidden
            }
        }
    }

    fun dismissOverlay() {
        val cur = _overlayState.value
        if (cur is ProximityOverlayState.NearbyReady) {
            rssiFilter.dismiss(cur.peerDeviceId, System.currentTimeMillis())
            if (cur.incomingFromMac) {
                scope.launch {
                    runCatching {
                        router.send(
                            type = MessageTypes.PROXIMITY_HANDOFF_REJECT,
                            payload = ProximityHandoffRejectPayload(cur.handoffId, "Dismissed on Android"),
                            serializer = ProximityHandoffRejectPayload.serializer(),
                            targetDeviceId = cur.peerDeviceId
                        )
                    }
                }
            }
        }
        _overlayState.value = ProximityOverlayState.Hidden
    }

    override suspend fun handle(envelope: RawWireEnvelope) {
        when (envelope.type) {
            MessageTypes.PROXIMITY_HANDOFF_INTENT -> {
                val intent = ProtocolCodec.decodePayload(envelope, ProximityHandoffIntentPayload.serializer())
                val peerName = pairedPeersProvider().firstOrNull { it.deviceId == envelope.deviceId }?.displayName ?: "Mac"
                _overlayState.value = ProximityOverlayState.NearbyReady(
                    handoffId = intent.handoffId,
                    peerDeviceId = envelope.deviceId,
                    peerName = peerName,
                    smoothedRssiDbm = intent.rssiDbm,
                    ephemeralTokenHex = intent.ephemeralTokenHex,
                    payloadTitle = intent.summaryTitle,
                    incomingFromMac = true
                )
            }

            MessageTypes.PROXIMITY_HANDOFF_CONFIRM -> {
                val confirm = ProtocolCodec.decodePayload(envelope, ProximityHandoffConfirmPayload.serializer())
                if (confirm.accepted) {
                    val descriptor = activePayloadProvider()
                    onExecuteWifiHandoff(envelope.deviceId, descriptor.kind)
                }
            }

            MessageTypes.PROXIMITY_HANDOFF_REJECT -> {
                val cur = _overlayState.value
                if (cur is ProximityOverlayState.HandingOff || cur is ProximityOverlayState.NearbyReady) {
                    _overlayState.value = ProximityOverlayState.Hidden
                }
            }
        }
    }

    private fun hasPermission(permission: String): Boolean =
        ContextCompat.checkSelfPermission(appContext, permission) == PackageManager.PERMISSION_GRANTED
}
