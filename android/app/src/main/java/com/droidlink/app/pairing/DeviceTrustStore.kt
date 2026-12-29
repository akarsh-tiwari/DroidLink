package com.droidlink.app.pairing

import android.content.Context
import android.content.SharedPreferences
import com.droidlink.app.protocol.DroidLinkPorts
import com.droidlink.app.protocol.ProtocolCodec
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.serialization.Serializable
import kotlinx.serialization.builtins.ListSerializer
import java.security.MessageDigest
import java.security.cert.X509Certificate

@Serializable
data class PairedMacRecord(
    val deviceId: String,
    val deviceName: String,
    val deviceModel: String,
    val platform: String = "macos",
    val certFingerprint: String,
    val certPem: String,
    val lastKnownIp: String? = null,
    val mdnsHostname: String? = null,
    val friendlyLabel: String? = null,
    val connectionPriority: Int = 100,
    val wsPort: Int = DroidLinkPorts.WS_PORT,
    val filePort: Int = DroidLinkPorts.FILE_PORT,
    val pairedAtMs: Long = System.currentTimeMillis(),
    val lastConnectedAtMs: Long? = null
) {
    val displayLabel: String get() = friendlyLabel?.takeIf { it.isNotBlank() } ?: deviceName
}

/**
 * Persistent trust store for paired Macs on Android.
 * Supports atomic overwrite of stale pinned certificates when a Mac or Android app is reinstalled and re-paired.
 */
class DeviceTrustStore(context: Context) {
    private val prefs: SharedPreferences =
        context.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)

    private val lock = Any()
    private val _pairedDevices = MutableStateFlow<List<PairedMacRecord>>(emptyList())
    val pairedDevices: StateFlow<List<PairedMacRecord>> = _pairedDevices.asStateFlow()

    init {
        load()
    }

    fun getDevice(deviceId: String): PairedMacRecord? =
        _pairedDevices.value.firstOrNull { it.deviceId == deviceId }

    fun getPrimaryDevice(): PairedMacRecord? =
        _pairedDevices.value
            .sortedWith(compareBy<PairedMacRecord> { it.connectionPriority }.thenByDescending { it.lastConnectedAtMs ?: it.pairedAtMs })
            .firstOrNull()

    fun getPrioritizedDevices(): List<PairedMacRecord> =
        _pairedDevices.value.sortedWith(
            compareBy<PairedMacRecord> { it.connectionPriority }
                .thenByDescending { it.lastConnectedAtMs ?: it.pairedAtMs }
        )

    fun updateProfile(
        deviceId: String,
        friendlyLabel: String? = null,
        mdnsHostname: String? = null,
        connectionPriority: Int? = null
    ) {
        synchronized(lock) {
            val updated = _pairedDevices.value.map { item ->
                if (item.deviceId != deviceId) {
                    item
                } else {
                    item.copy(
                        friendlyLabel = if (friendlyLabel != null) friendlyLabel.trim().ifEmpty { null } else item.friendlyLabel,
                        mdnsHostname = if (mdnsHostname != null) mdnsHostname.trim().ifEmpty { null } else item.mdnsHostname,
                        connectionPriority = connectionPriority?.coerceIn(1, 999) ?: item.connectionPriority
                    )
                }
            }
            _pairedDevices.value = updated
            persistLocked(updated)
        }
    }

    fun verifyPinnedCertificate(deviceId: String, presentedFingerprint: String): Boolean {
        val record = getDevice(deviceId) ?: return false
        return normalizeFingerprint(record.certFingerprint) == normalizeFingerprint(presentedFingerprint)
    }

    /**
     * Atomically upserts a paired Mac record and wipes any stale pinned certificate matching
     * either the same `deviceId` or (on reinstall) the same `deviceName` + `platform`.
     */
    fun upsertPairedDevice(record: PairedMacRecord, replaceMatchingName: Boolean = true) {
        synchronized(lock) {
            val existingById = _pairedDevices.value.firstOrNull { it.deviceId == record.deviceId }
            val normalized = record.copy(
                certFingerprint = normalizeFingerprint(record.certFingerprint),
                friendlyLabel = record.friendlyLabel ?: existingById?.friendlyLabel,
                mdnsHostname = record.mdnsHostname ?: existingById?.mdnsHostname,
                connectionPriority = if (record.connectionPriority != 100) record.connectionPriority else (existingById?.connectionPriority ?: 100),
                pairedAtMs = existingById?.pairedAtMs ?: System.currentTimeMillis(),
                lastConnectedAtMs = record.lastConnectedAtMs ?: System.currentTimeMillis()
            )

            val updated = _pairedDevices.value
                .filterNot { existing ->
                    existing.deviceId == normalized.deviceId || (
                        replaceMatchingName &&
                            existing.platform.equals(normalized.platform, ignoreCase = true) &&
                            existing.deviceName.equals(normalized.deviceName, ignoreCase = true)
                        )
                } + normalized

            _pairedDevices.value = updated
            persistLocked(updated)
        }
    }

    fun updateEndpoint(
        deviceId: String,
        lastKnownIp: String?,
        wsPort: Int? = null,
        filePort: Int? = null,
        connectedNow: Boolean = false
    ) {
        synchronized(lock) {
            val current = _pairedDevices.value
            val updated = current.map { item ->
                if (item.deviceId != deviceId) {
                    item
                } else {
                    item.copy(
                        lastKnownIp = if (!lastKnownIp.isNullOrBlank() && lastKnownIp != "127.0.0.1") {
                            lastKnownIp
                        } else {
                            item.lastKnownIp
                        },
                        wsPort = wsPort ?: item.wsPort,
                        filePort = filePort ?: item.filePort,
                        lastConnectedAtMs = if (connectedNow) System.currentTimeMillis() else item.lastConnectedAtMs
                    )
                }
            }
            _pairedDevices.value = updated
            persistLocked(updated)
        }
    }

    fun unpair(deviceId: String) {
        synchronized(lock) {
            val updated = _pairedDevices.value.filterNot { it.deviceId == deviceId }
            _pairedDevices.value = updated
            persistLocked(updated)
        }
    }

    fun clearAll() {
        synchronized(lock) {
            _pairedDevices.value = emptyList()
            persistLocked(emptyList())
        }
    }

    private fun load() {
        synchronized(lock) {
            val raw = prefs.getString(KEY_PAIRED_LIST, null) ?: return
            runCatching {
                ProtocolCodec.json.decodeFromString(
                    ListSerializer(PairedMacRecord.serializer()),
                    raw
                )
            }.onSuccess { list ->
                _pairedDevices.value = list
            }
        }
    }

    private fun persistLocked(list: List<PairedMacRecord>) {
        val raw = ProtocolCodec.json.encodeToString(
            ListSerializer(PairedMacRecord.serializer()),
            list
        )
        prefs.edit().putString(KEY_PAIRED_LIST, raw).apply()
    }

    companion object {
        private const val PREFS_NAME = "droidlink_trust_store_v2"
        private const val KEY_PAIRED_LIST = "paired_macs_json"

        fun normalizeFingerprint(fp: String): String =
            fp.lowercase().replace(":", "").replace(" ", "")

        fun sha256Fingerprint(cert: X509Certificate): String {
            val digest = MessageDigest.getInstance("SHA-256").digest(cert.encoded)
            return digest.joinToString("") { "%02x".format(it) }
        }
    }
}
