package com.macconnect.app.protocol

import com.google.gson.Gson
import com.google.gson.JsonObject
import com.google.gson.annotations.SerializedName
import com.google.gson.reflect.TypeToken
import java.net.URI
import java.net.URLDecoder
import java.net.URLEncoder
import java.nio.charset.StandardCharsets
import java.security.MessageDigest
import java.util.UUID
import javax.crypto.Mac
import javax.crypto.spec.SecretKeySpec

object WireProtocol {
    const val APP_NAME = "DroidLink"
    const val APP_VERSION = "3.1.0"
    const val VERSION = 2
    const val MAX_SUPPORTED_VERSION = 3
    const val MIN_COMPATIBLE_VERSION = 1
    const val URI_SCHEME = "droidlink"
    const val BONJOUR_SERVICE_TYPE = "_droidlink._tcp."
    const val DEFAULT_SAVE_SUBFOLDER = "DroidLink"

    object Capabilities {
        const val FILES = "files"
        const val RESUME = "resume"
        const val FOLDERS = "folders"
        const val THUMBNAILS = "thumbnails"
        const val CLIPBOARD_E2EE = "clipboard_e2ee"
        const val NOTIFICATIONS = "notifications"
        const val CALLS = "calls"
        const val SMS = "sms"
        const val BATTERY = "battery"
        const val VIRTUAL_WEBCAM_V2 = "virtual_webcam_v2"
        const val BLE_PROXIMITY_CHIPKAO_V2 = "ble_proximity_chipkao_v2"
        const val PARALLEL_CHUNKED_TRANSFER_V2 = "parallel_chunked_transfer_v2"
        const val MULTI_HOST_PAIRING_V2 = "multi_host_pairing_v2"
        const val WIRELESS_TRACKPAD_V2 = "wireless_trackpad_v2"
        const val REVERSE_AUDIO_V2 = "reverse_audio_v2"
        const val NATIVE_VIRTUAL_MIC_V2 = "native_virtual_mic_v2"
        const val BLE_PROXIMITY_AUTOLOCK_V2 = "ble_proximity_autolock_v2"
        const val APP_NOTIFICATION_FILTER_V2 = "app_notification_filter_v2"
        const val RICH_NOTIFICATION_ACTIONS_V2 = "rich_notification_actions_v2"
        const val CALL_HISTORY_DIALER_V2 = "call_history_dialer_v2"
        const val DND_BIDIRECTIONAL_V2 = "dnd_bidirectional_v2"
        const val STORAGE_DASHBOARD_V2 = "storage_dashboard_v2"
        const val CLIPBOARD_PINNED_FILE_V2 = "clipboard_pinned_file_v2"
        const val FIND_MY_MAC_V2 = "find_my_mac_v2"
        const val SCREENSHOT_AUTOPUSH_V2 = "screenshot_autopush_v2"
        const val QUICK_NOTES_V2 = "quick_notes_v2"
        const val SCHEDULED_BACKUP_V2 = "scheduled_backup_v2"
        const val ZERO_ADB_MIRROR_V3 = "zero_adb_mirror_v3"
        const val ENCRYPTED_WEBCAM_V3 = "encrypted_webcam_v3"
        const val CONTINUITY_HANDOFF_V3 = "continuity_handoff_v3"
        const val MAC_QUICK_ACTIONS_V3 = "mac_quick_actions_v3"
        const val OTP_BRIDGE_V3 = "otp_bridge_v3"
        const val FOCUS_TIMER_V3 = "focus_timer_v3"
        const val VFS_V3 = "vfs_v3"
        const val DELTA_SYNC_V3 = "delta_sync_v3"
        const val CAMERA_ROLL_LAZY_V3 = "camera_roll_lazy_v3"
        const val QUICK_SHARE_OUTBOUND_V3 = "quick_share_outbound_v3"
        const val APK_INSTALL_V3 = "apk_install_v3"
        const val UNIVERSAL_CONTROL_V3 = "universal_control_v3"
        const val EXTENDED_DISPLAY_V3 = "extended_display_v3"
        const val BLE_INSTANT_HOTSPOT_V3 = "ble_instant_hotspot_v3"
        const val DOC_SCANNER_PDF_V3 = "doc_scanner_pdf_v3"
        const val BIOMETRIC_SUDO_SSH_V3 = "biometric_sudo_ssh_v3"
        const val SINGLE_APP_MIRROR_V3 = "single_app_mirror_v3"
        const val ON_DEVICE_OCR_V3 = "on_device_ocr_v3"
        const val LIVE_WEBCAM_CONTROLS_V3 = "live_webcam_controls_v3"
        const val VOICE_DICTATION_V3 = "voice_dictation_v3"
        const val SMART_OTP_AUTOFILL_V3 = "smart_otp_autofill_v3"
        const val BROWSER_TAB_HANDOFF_V3 = "browser_tab_handoff_v3"
        const val MACRO_DECK_V3 = "macro_deck_v3"
        const val PRIVACY_BLACKOUT_V3 = "privacy_blackout_v3"
        const val CALL_AUDIO_AUTOMATION_V3 = "call_audio_automation_v3"
        const val DIAGNOSTICS_HEALTH_V3 = "diagnostics_health_v3"
        const val ECO_POWER_FSM_V3 = "eco_power_fsm_v3"
        const val OFFLINE_QUEUE_V3 = "offline_queue_v3"
        const val BLE_COMPACT_15M_V3 = "ble_compact_15m_v3"
        const val MAC_REMOTE_DESKTOP_V3 = "mac_remote_desktop_v3"

        val defaultV2: List<String> = listOf(
            FILES, RESUME, FOLDERS, THUMBNAILS, CLIPBOARD_E2EE,
            NOTIFICATIONS, CALLS, SMS, BATTERY,
            VIRTUAL_WEBCAM_V2, BLE_PROXIMITY_CHIPKAO_V2,
            PARALLEL_CHUNKED_TRANSFER_V2, MULTI_HOST_PAIRING_V2,
            WIRELESS_TRACKPAD_V2, REVERSE_AUDIO_V2,
            NATIVE_VIRTUAL_MIC_V2, BLE_PROXIMITY_AUTOLOCK_V2,
            APP_NOTIFICATION_FILTER_V2, RICH_NOTIFICATION_ACTIONS_V2,
            CALL_HISTORY_DIALER_V2, DND_BIDIRECTIONAL_V2,
            STORAGE_DASHBOARD_V2, CLIPBOARD_PINNED_FILE_V2,
            FIND_MY_MAC_V2, SCREENSHOT_AUTOPUSH_V2,
            QUICK_NOTES_V2, SCHEDULED_BACKUP_V2,
            ZERO_ADB_MIRROR_V3, ENCRYPTED_WEBCAM_V3,
            CONTINUITY_HANDOFF_V3, MAC_QUICK_ACTIONS_V3,
            OTP_BRIDGE_V3, FOCUS_TIMER_V3,
            VFS_V3, DELTA_SYNC_V3, CAMERA_ROLL_LAZY_V3, QUICK_SHARE_OUTBOUND_V3,
            APK_INSTALL_V3, UNIVERSAL_CONTROL_V3, EXTENDED_DISPLAY_V3, BLE_INSTANT_HOTSPOT_V3,
            DOC_SCANNER_PDF_V3, BIOMETRIC_SUDO_SSH_V3, SINGLE_APP_MIRROR_V3, ON_DEVICE_OCR_V3,
            LIVE_WEBCAM_CONTROLS_V3, VOICE_DICTATION_V3, SMART_OTP_AUTOFILL_V3,
            BROWSER_TAB_HANDOFF_V3, MACRO_DECK_V3, PRIVACY_BLACKOUT_V3,
            CALL_AUDIO_AUTOMATION_V3, DIAGNOSTICS_HEALTH_V3, ECO_POWER_FSM_V3,
            OFFLINE_QUEUE_V3, BLE_COMPACT_15M_V3, MAC_REMOTE_DESKTOP_V3
        )
    }

    const val DEFAULT_CONTROL_PORT = 47921
    const val DEFAULT_TRANSFER_PORT = 47922
    const val UDP_BEACON_PORT = 47923
    const val VIRTUAL_WEBCAM_PORT = 47924
    const val MIRROR_STREAM_PORT = 47925
    const val CHUNKED_TRANSFER_PORT = 47926
    const val EXTENDED_DISPLAY_STREAM_PORT = 47927
    const val MAC_REMOTE_DESKTOP_STREAM_PORT = 47930
    const val USB_FORWARDED_CONTROL_PORT = 47931
    const val USB_FORWARDED_TRANSFER_PORT = 47932

    const val MAX_CONTROL_FRAME_BYTES = 2 * 1024 * 1024
    const val MAX_TRANSFER_HEADER_BYTES = 64 * 1024
    const val MAX_CLIPBOARD_IMAGE_BYTES = 2 * 1024 * 1024
    const val MAX_FILES_PER_OFFER = 1000
    const val FILE_CHUNK_SIZE = 256 * 1024
    const val PARALLEL_TRANSFER_STREAMS = 4

    object BinaryStatus {
        const val REJECTED: Int = 0
        const val READY: Int = 1
        const val VERIFIED_OK: Int = 2
        const val HASH_MISMATCH: Int = 3
        const val RESUME_OFFSET: Int = 4
    }

    object MessageType {
        const val HELLO = "hello"
        const val HELLO_ACK = "hello_ack"
        const val HELLO_UNTRUSTED = "hello_untrusted"
        const val PAIR_REQUEST = "pair_request"
        const val PAIR_RESPONSE = "pair_response"
        const val PAIR_REVOKE = "pair_revoke"
        const val PING = "ping"
        const val PONG = "pong"
        const val BATTERY_STATUS = "battery_status"
        const val CLIPBOARD_UPDATE = "clipboard_update"
        const val NOTIFICATION_POST = "notification_post"
        const val NOTIFICATION_DISMISS = "notification_dismiss"
        const val NOTIFICATION_REPLY = "notification_reply"
        const val CALL_EVENT = "call_event"
        const val CALL_ACTION = "call_action"
        const val SMS_EVENT = "sms_event"
        const val SMS_REPLY = "sms_reply"
        const val TRANSFER_OFFER = "transfer_offer"
        const val TRANSFER_ACCEPT = "transfer_accept"
        const val TRANSFER_REJECT = "transfer_reject"
        const val TRANSFER_CANCEL = "transfer_cancel"
        const val TRANSFER_PROGRESS = "transfer_progress"
        const val TRANSFER_COMPLETE = "transfer_complete"
        const val URL_SHARE = "url_share"
        const val TEXT_SHARE = "text_share"
        const val PROXIMITY_HANDOFF_INTENT = "proximity_handoff_intent"
        const val PROXIMITY_HANDOFF_CONFIRM = "proximity_handoff_confirm"
        const val PROXIMITY_HANDOFF_CANCEL = "proximity_handoff_cancel"
        const val CHUNKED_TRANSFER_OFFER = "chunked_transfer_offer"
        const val CHUNKED_TRANSFER_ACCEPT = "chunked_transfer_accept"
        const val CHUNKED_TRANSFER_PAUSE = "chunked_transfer_pause"
        const val CHUNKED_TRANSFER_RESUME = "chunked_transfer_resume"
        const val CHUNKED_TRANSFER_CHUNK_ACK = "chunked_transfer_chunk_ack"
        const val CHUNKED_TRANSFER_COMPLETE = "chunked_transfer_complete"
        const val AV_STREAM_TELEMETRY = "av_stream_telemetry"
        const val HOST_PROFILE_SYNC = "host_profile_sync"
    }

    val gson: Gson = Gson()

    fun sha256Hex(bytes: ByteArray): String {
        val digest = MessageDigest.getInstance("SHA-256").digest(bytes)
        return digest.joinToString("") { "%02X".format(it) }
    }

    fun sasCode(fingerprintA: String, fingerprintB: String): String {
        val a = fingerprintA.uppercase()
        val b = fingerprintB.uppercase()
        val ordered = if (a < b) "$a:$b" else "$b:$a"
        val digest = MessageDigest.getInstance("SHA-256").digest(ordered.toByteArray(StandardCharsets.UTF_8))
        val num = (((digest[0].toLong() and 0xFF) shl 24) or
                ((digest[1].toLong() and 0xFF) shl 16) or
                ((digest[2].toLong() and 0xFF) shl 8) or
                (digest[3].toLong() and 0xFF)) % 1_000_000L
        return "%06d".format(num)
    }

    fun qrPairingProof(token: String, clientFingerprint: String, serverFingerprint: String): String {
        val mac = Mac.getInstance("HmacSHA256")
        mac.init(SecretKeySpec(token.toByteArray(StandardCharsets.UTF_8), "HmacSHA256"))
        val msg = "${clientFingerprint.uppercase()}:${serverFingerprint.uppercase()}"
        val out = mac.doFinal(msg.toByteArray(StandardCharsets.UTF_8))
        return out.joinToString("") { "%02X".format(it) }
    }

    fun <T> encodeEnvelope(type: String, deviceId: String, payload: T): String {
        val env = WireEnvelope(
            v = VERSION,
            id = UUID.randomUUID().toString(),
            type = type,
            ts = System.currentTimeMillis(),
            deviceId = deviceId,
            payload = payload
        )
        return gson.toJson(env)
    }

    inline fun <reified T> decodeEnvelopePayload(rawJson: String): WireEnvelope<T>? {
        return try {
            val typeToken = TypeToken.getParameterized(WireEnvelope::class.java, T::class.java).type
            gson.fromJson<WireEnvelope<T>>(rawJson, typeToken)
        } catch (_: Exception) {
            null
        }
    }

    fun decodeHeader(rawJson: String): WireEnvelopeHeader? {
        if (rawJson.length > MAX_CONTROL_FRAME_BYTES) return null
        return try {
            val obj = gson.fromJson(rawJson, JsonObject::class.java) ?: return null
            val v = obj.get("v")?.asInt ?: return null
            if (v !in MIN_COMPATIBLE_VERSION..MAX_SUPPORTED_VERSION) return null
            val id = obj.get("id")?.asString ?: return null
            val type = obj.get("type")?.asString ?: return null
            val ts = obj.get("ts")?.asLong ?: 0L
            val devId = obj.get("deviceId")?.asString ?: return null
            WireEnvelopeHeader(v, id, type, ts, devId)
        } catch (_: Exception) {
            null
        }
    }
}

object InputGuard {
    /**
     * Accepts RFC 1918 private LAN (`10/8`, `172.16/12`, `192.168/16` including Wi-Fi Direct `192.168.49.x`)
     * and RFC 3927 link-local P2P (`169.254.1.0`–`169.254.254.255`) for routerless Wi-Fi Direct / Ad-Hoc transfers.
     */
    fun isLocalPeerIpv4(ip: String): Boolean {
        val parts = ip.split(".")
        if (parts.size != 4) return false
        val octets = IntArray(4)
        for (i in 0..3) {
            val p = parts[i]
            if (p.isEmpty() || p.length > 3 || !p.all { it in '0'..'9' }) return false
            if (p.length > 1 && p[0] == '0') return false
            val v = p.toIntOrNull() ?: return false
            if (v !in 0..255) return false
            octets[i] = v
        }
        if (octets[3] == 0 || octets[3] == 255) return false
        return when {
            octets[0] == 10 -> true
            octets[0] == 172 && octets[1] in 16..31 -> true
            octets[0] == 192 && octets[1] == 168 -> true
            octets[0] == 169 && octets[1] == 254 && octets[2] in 1..254 -> true
            else -> false
        }
    }

    fun isLoopbackOrLocalPeerIpv4(ip: String): Boolean {
        return ip == "127.0.0.1" || isLocalPeerIpv4(ip)
    }

    /**
     * Accepts loopback (`127.0.0.1`, `::1`), RFC 1918 / RFC 3927 local IPv4,
     * and IPv6 link-local (`fe80::/10`) / Unique Local (`fc00::/7`) for Bonjour IPv6 connections.
     */
    fun isAllowedPeerAddress(rawHost: String): Boolean {
        val clean = rawHost.substringBefore('%').removePrefix("[").removeSuffix("]").removePrefix("::ffff:").trim()
        if (clean == "127.0.0.1" || clean == "::1" || clean == "0:0:0:0:0:0:0:1") return true
        if (isLocalPeerIpv4(clean)) return true
        val lower = clean.lowercase()
        if (lower.contains(':')) {
            return lower.startsWith("fe80:") || lower.startsWith("fc") || lower.startsWith("fd")
        }
        return false
    }

    /**
     * Accepts RFC 6598 CGNAT (`100.64.0.0/10`) used by private mesh VPNs such as Tailscale & Headscale.
     */
    fun isMeshVpnCgnatIpv4(ip: String): Boolean {
        val parts = ip.split(".")
        if (parts.size != 4) return false
        val octets = IntArray(4)
        for (i in 0..3) {
            val p = parts[i]
            if (p.isEmpty() || p.length > 3 || !p.all { it in '0'..'9' }) return false
            if (p.length > 1 && p[0] == '0') return false
            val v = p.toIntOrNull() ?: return false
            if (v !in 0..255) return false
            octets[i] = v
        }
        if (octets[0] != 100 || octets[1] !in 64..127) return false
        if (octets[1] == 64 && octets[2] == 0 && octets[3] == 0) return false
        if (octets[1] == 127 && octets[2] == 255 && octets[3] == 255) return false
        return true
    }

    /**
     * Direct Continuity peer validator supporting local LAN / loopback / IPv6 link-local (`isAllowedPeerAddress`)
     * plus private Mesh VPN CGNAT (`100.64.0.0/10`) whenever `lanOnlyStrict` is false.
     */
    fun isDirectContinuityPeerAddress(rawHost: String, lanOnlyStrict: Boolean = false): Boolean {
        val clean = rawHost.substringBefore('%').removePrefix("[").removeSuffix("]").removePrefix("::ffff:").trim()
        if (isAllowedPeerAddress(clean)) return true
        return !lanOnlyStrict && isMeshVpnCgnatIpv4(clean)
    }

    fun parseHostAndPort(raw: String, defaultPort: Int = WireProtocol.DEFAULT_CONTROL_PORT): Pair<String, Int>? {
        val trimmed = raw.trim()
        if (trimmed.isEmpty()) return null
        return if (trimmed.contains(':') && trimmed.count { it == ':' } == 1) {
            val host = trimmed.substringBefore(':').trim()
            val port = trimmed.substringAfter(':').trim().toIntOrNull() ?: return null
            if (isLoopbackOrLocalPeerIpv4(host) && isValidPort(port)) host to port else null
        } else {
            if (isLoopbackOrLocalPeerIpv4(trimmed) && isValidPort(defaultPort)) trimmed to defaultPort else null
        }
    }

    fun isValidPort(port: Int): Boolean = port in 1024..65535

    fun isValidSha256Hex(hex: String): Boolean {
        return hex.length == 64 && hex.all { it in '0'..'9' || it in 'A'..'F' || it in 'a'..'f' }
    }

    fun isValidSha256PrefixHex(hex: String): Boolean {
        return hex.length in 16..64 && hex.length % 2 == 0 &&
                hex.all { it in '0'..'9' || it in 'A'..'F' || it in 'a'..'f' }
    }

    fun isSafeIdentifier(id: String): Boolean {
        if (id.length !in 4..128 || id.startsWith("-")) return false
        return id.all { it.isLetterOrDigit() || it == '_' || it == '-' || it == ':' }
    }

    fun isSafePairingSecret(secret: String): Boolean {
        return secret.length in 6..64 && secret.all { it in 'A'..'Z' || it in 'a'..'z' || it in '0'..'9' }
    }

    fun sanitizeFileName(raw: String): String {
        val base = raw.split('/', '\\').lastOrNull().orEmpty()
        val sb = StringBuilder()
        for (ch in base) {
            val code = ch.code
            val isControl = code < 0x20 || code in 0x7F..0x9F
            val isBidi = code in 0x200B..0x200F || code in 0x202A..0x202E || code in 0x2066..0x2069 || code == 0xFEFF
            if (isControl || isBidi) continue
            sb.append(if (ch == ':' || ch == '*' || ch == '?' || ch == '"' || ch == '<' || ch == '>' || ch == '|') '-' else ch)
        }
        var cleaned = sb.toString().trim().trimStart('.')
        if (cleaned.isEmpty()) cleaned = "file"
        var ext = ""
        val dot = cleaned.lastIndexOf('.')
        if (dot > 0 && cleaned.length - dot <= 20) {
            ext = cleaned.substring(dot)
            cleaned = cleaned.substring(0, dot)
        }
        while (cleaned.toByteArray(StandardCharsets.UTF_8).size + ext.toByteArray(StandardCharsets.UTF_8).size > 200 && cleaned.isNotEmpty()) {
            cleaned = cleaned.dropLast(1)
        }
        return cleaned.ifEmpty { "file" } + ext
    }

    fun sanitizeRelativeFolder(raw: String?): String? {
        if (raw.isNullOrBlank()) return null
        val segments = raw.replace('\\', '/')
            .split('/')
            .map { it.trim() }
            .filter { it.isNotEmpty() && it != "." && it != ".." }
            .take(8)
            .map { sanitizeFileName(it) }
        return if (segments.isEmpty()) null else segments.joinToString("/")
    }

    fun sanitizeLabel(raw: String, fallback: String): String {
        val sb = StringBuilder()
        for (ch in raw) {
            val c = ch.code
            if (c < 0x20 || c in 0x7F..0x9F) sb.append(' ') else sb.append(ch)
        }
        val trimmed = sb.toString().trim().take(60)
        return trimmed.ifEmpty { fallback }
    }

    fun nonCollidingName(desired: String, existingLower: MutableSet<String>): String {
        val clean = sanitizeFileName(desired)
        val dot = clean.lastIndexOf('.')
        val base = if (dot > 0) clean.substring(0, dot) else clean
        val ext = if (dot > 0) clean.substring(dot) else ""
        var candidate = clean
        var n = 2
        while (existingLower.contains(candidate.lowercase())) {
            candidate = "$base ($n)$ext"
            n++
        }
        existingLower.add(candidate.lowercase())
        return candidate
    }
}

data class WireEnvelope<T>(
    @SerializedName("v") val v: Int = WireProtocol.VERSION,
    @SerializedName("id") val id: String = UUID.randomUUID().toString(),
    @SerializedName("type") val type: String,
    @SerializedName("ts") val ts: Long = System.currentTimeMillis(),
    @SerializedName("deviceId") val deviceId: String,
    @SerializedName("payload") val payload: T
)

data class WireEnvelopeHeader(
    @SerializedName("v") val v: Int,
    @SerializedName("id") val id: String,
    @SerializedName("type") val type: String,
    @SerializedName("ts") val ts: Long,
    @SerializedName("deviceId") val deviceId: String
)

data class HelloPayload(
    @SerializedName("deviceName") val deviceName: String,
    @SerializedName("platform") val platform: String,
    @SerializedName("model") val model: String,
    @SerializedName("osVersion") val osVersion: String,
    @SerializedName("controlPort") val controlPort: Int,
    @SerializedName("transferPort") val transferPort: Int,
    @SerializedName("certFingerprint") val certFingerprint: String,
    @SerializedName("capabilities") val capabilities: List<String>,
    @SerializedName("ephemeralPubKey") val ephemeralPubKey: String? = null,
    @SerializedName("protocolVersion") val protocolVersion: Int = WireProtocol.VERSION
)

data class NegotiatedSessionCapabilities(
    val negotiatedVersion: Int,
    val activeCapabilities: Set<String>
) {
    fun supports(capability: String): Boolean = capability in activeCapabilities
    val isV2: Boolean get() = negotiatedVersion >= 2

    companion object {
        val V1_FALLBACK = NegotiatedSessionCapabilities(
            negotiatedVersion = WireProtocol.MIN_COMPATIBLE_VERSION,
            activeCapabilities = emptySet()
        )
    }
}

object ProtocolNegotiator {
    fun negotiate(
        localVersion: Int = WireProtocol.MAX_SUPPORTED_VERSION,
        peerVersion: Int?,
        localCapabilities: Collection<String> = WireProtocol.Capabilities.defaultV2,
        peerCapabilities: Collection<String>?
    ): NegotiatedSessionCapabilities {
        val effectivePeerVersion = (peerVersion ?: 1).coerceAtLeast(WireProtocol.MIN_COMPATIBLE_VERSION)
        val negotiatedVersion = minOf(localVersion, effectivePeerVersion)
        val peerSet = peerCapabilities?.toSet().orEmpty()
        val intersection = localCapabilities.toSet().intersect(peerSet)
        val filtered = if (negotiatedVersion < 2) {
            intersection.filterNot { it.endsWith("_v2") }.toSet()
        } else {
            intersection
        }
        return NegotiatedSessionCapabilities(
            negotiatedVersion = negotiatedVersion,
            activeCapabilities = filtered
        )
    }
}

data class PairRequestPayload(
    @SerializedName("deviceName") val deviceName: String,
    @SerializedName("model") val model: String,
    @SerializedName("platform") val platform: String,
    @SerializedName("certFingerprint") val certFingerprint: String,
    @SerializedName("qrProof") val qrProof: String?,
    @SerializedName("transferPort") val transferPort: Int,
    @SerializedName("ephemeralPubKey") val ephemeralPubKey: String? = null
)

data class PairResponsePayload(
    @SerializedName("accepted") val accepted: Boolean,
    @SerializedName("deviceName") val deviceName: String,
    @SerializedName("model") val model: String,
    @SerializedName("certFingerprint") val certFingerprint: String,
    @SerializedName("reason") val reason: String?,
    @SerializedName("transferPort") val transferPort: Int,
    @SerializedName("ephemeralPubKey") val ephemeralPubKey: String? = null
)

class EmptyPayload

data class PingPongPayload(
    @SerializedName("sentAtMs") val sentAtMs: Long
)

data class BatteryStatusPayload(
    @SerializedName("percent") val percent: Int,
    @SerializedName("isCharging") val isCharging: Boolean,
    @SerializedName("isFull") val isFull: Boolean,
    @SerializedName("temperatureC") val temperatureC: Double?,
    @SerializedName("lowBatteryWarning") val lowBatteryWarning: Boolean
)

data class ClipboardUpdatePayload(
    @SerializedName("clipId") val clipId: String,
    @SerializedName("mimeType") val mimeType: String,
    @SerializedName("contentHash") val contentHash: String,
    @SerializedName("textContent") val textContent: String?,
    @SerializedName("imageBase64") val imageBase64: String?,
    @SerializedName("cipherBox") val cipherBox: String? = null
)

data class NotificationPostPayload(
    @SerializedName("notifKey") val notifKey: String,
    @SerializedName("packageName") val packageName: String,
    @SerializedName("appName") val appName: String,
    @SerializedName("title") val title: String,
    @SerializedName("body") val body: String,
    @SerializedName("timestampMs") val timestampMs: Long,
    @SerializedName("canReply") val canReply: Boolean,
    @SerializedName("actions") val actions: List<String>,
    @SerializedName("category") val category: String?
)

data class NotificationDismissPayload(@SerializedName("notifKey") val notifKey: String)

data class NotificationReplyPayload(
    @SerializedName("notifKey") val notifKey: String,
    @SerializedName("replyText") val replyText: String
)

data class CallEventPayload(
    @SerializedName("callId") val callId: String,
    @SerializedName("state") val state: String,
    @SerializedName("phoneNumber") val phoneNumber: String,
    @SerializedName("callerName") val callerName: String?,
    @SerializedName("timestampMs") val timestampMs: Long,
    @SerializedName("canAnswer") val canAnswer: Boolean,
    @SerializedName("canReject") val canReject: Boolean
)

data class CallActionPayload(
    @SerializedName("callId") val callId: String,
    @SerializedName("action") val action: String
)

data class SmsEventPayload(
    @SerializedName("messageId") val messageId: String,
    @SerializedName("senderNumber") val senderNumber: String,
    @SerializedName("senderName") val senderName: String?,
    @SerializedName("body") val body: String,
    @SerializedName("timestampMs") val timestampMs: Long,
    @SerializedName("notifKey") val notifKey: String?
)

data class SmsReplyPayload(
    @SerializedName("messageId") val messageId: String,
    @SerializedName("recipientNumber") val recipientNumber: String,
    @SerializedName("body") val body: String,
    @SerializedName("notifKey") val notifKey: String?
)

data class TransferFileDescriptor(
    @SerializedName("fileId") val fileId: String,
    @SerializedName("name") val name: String,
    @SerializedName("size") val size: Long,
    @SerializedName("mimeType") val mimeType: String,
    @SerializedName("sha256") val sha256: String,
    @SerializedName("relativePath") val relativePath: String? = null,
    @SerializedName("previewBase64") val previewBase64: String? = null
)

data class TransferOfferPayload(
    @SerializedName("sessionId") val sessionId: String,
    @SerializedName("sessionSecret") val sessionSecret: String,
    @SerializedName("senderName") val senderName: String,
    @SerializedName("files") val files: List<TransferFileDescriptor>,
    @SerializedName("totalBytes") val totalBytes: Long,
    @SerializedName("transferPort") val transferPort: Int
)

data class TransferDecisionPayload(
    @SerializedName("sessionId") val sessionId: String,
    @SerializedName("accepted") val accepted: Boolean,
    @SerializedName("reason") val reason: String?,
    @SerializedName("transferPort") val transferPort: Int
)

data class TransferCancelPayload(
    @SerializedName("sessionId") val sessionId: String,
    @SerializedName("reason") val reason: String?
)

data class TransferProgressPayload(
    @SerializedName("sessionId") val sessionId: String,
    @SerializedName("bytesTransferred") val bytesTransferred: Long,
    @SerializedName("totalBytes") val totalBytes: Long
)

data class TransferCompletePayload(
    @SerializedName("sessionId") val sessionId: String,
    @SerializedName("verifiedCount") val verifiedCount: Int
)

data class BinaryStreamHeader(
    @SerializedName("sessionId") val sessionId: String,
    @SerializedName("sessionSecret") val sessionSecret: String,
    @SerializedName("fileId") val fileId: String,
    @SerializedName("name") val name: String,
    @SerializedName("size") val size: Long,
    @SerializedName("sha256") val sha256: String,
    @SerializedName("offset") val offset: Long,
    @SerializedName("relativePath") val relativePath: String? = null
)

data class UrlSharePayload(
    @SerializedName("url") val url: String,
    @SerializedName("title") val title: String?
)

data class TextSharePayload(
    @SerializedName("text") val text: String,
    @SerializedName("title") val title: String?
)

data class UdpDiscoveryBeacon(
    @SerializedName("t") val t: String = "dl_beacon",
    @SerializedName("v") val v: Int = WireProtocol.VERSION,
    @SerializedName("id") val id: String,
    @SerializedName("name") val name: String,
    @SerializedName("plat") val plat: String,
    @SerializedName("model") val model: String,
    @SerializedName("ip") val ip: String,
    @SerializedName("ws") val ws: Int,
    @SerializedName("xfer") val xfer: Int,
    @SerializedName("fp") val fp: String,
    @SerializedName("band") val band: String? = null
)

data class PairingUri(
    val deviceId: String,
    val deviceName: String,
    val ip: String,
    val controlPort: Int,
    val transferPort: Int,
    val certFingerprint: String,
    val token: String
) {
    fun toUriString(): String {
        fun enc(s: String) = URLEncoder.encode(s, StandardCharsets.UTF_8.name()).replace("+", "%20")
        val sb = StringBuilder("${WireProtocol.URI_SCHEME}://pair?d=${enc(deviceId)}&n=${enc(deviceName)}&i=${enc(ip)}")
        if (controlPort != WireProtocol.DEFAULT_CONTROL_PORT) sb.append("&p=$controlPort")
        if (transferPort != WireProtocol.DEFAULT_TRANSFER_PORT) sb.append("&x=$transferPort")
        sb.append("&f=${certFingerprint.uppercase()}&t=${enc(token)}")
        return sb.toString()
    }

    companion object {
        fun parse(raw: String): PairingUri? {
            val trimmed = raw.trim()
            if (trimmed.startsWith("dl2://", ignoreCase = true)) {
                val invite = com.droidlink.app.protocol.DroidLinkPairingInvitation.parse(trimmed) ?: return null
                val validIp = invite.hosts.firstOrNull { InputGuard.isLocalPeerIpv4(it) } ?: return null
                val safeId = invite.deviceId.takeIf { InputGuard.isSafeIdentifier(it) } ?: return null
                val safeFp = invite.certFingerprint.uppercase().takeIf { InputGuard.isValidSha256PrefixHex(it) } ?: return null
                val safeToken = invite.pairingToken.takeIf { InputGuard.isSafePairingSecret(it) } ?: return null
                if (!InputGuard.isValidPort(invite.wsPort) || !InputGuard.isValidPort(invite.filePort)) return null
                return PairingUri(
                    deviceId = safeId,
                    deviceName = InputGuard.sanitizeLabel(invite.deviceName, "Mac"),
                    ip = validIp,
                    controlPort = invite.wsPort,
                    transferPort = invite.filePort,
                    certFingerprint = safeFp,
                    token = safeToken
                )
            }
            return try {
                val uri = URI(trimmed)
                val scheme = uri.scheme?.lowercase() ?: return null
                if (scheme != "droidlink" && scheme != "macconnect") return null
                if (!uri.host.equals("pair", ignoreCase = true)) return null
                val params = mutableMapOf<String, String>()
                val rawQuery = uri.rawQuery ?: return null
                for (pair in rawQuery.split("&")) {
                    val idx = pair.indexOf('=')
                    if (idx <= 0) continue
                    val k = URLDecoder.decode(pair.substring(0, idx), StandardCharsets.UTF_8.name())
                    val v = URLDecoder.decode(pair.substring(idx + 1), StandardCharsets.UTF_8.name())
                    params[k] = v
                }
                fun getAny(vararg keys: String): String? = keys.firstNotNullOfOrNull { params[it]?.takeIf { v -> v.isNotBlank() } }

                val id = getAny("d", "id")?.takeIf { InputGuard.isSafeIdentifier(it) } ?: return null
                val name = getAny("n", "name") ?: return null
                val ip = getAny("i", "ip")?.takeIf { InputGuard.isLocalPeerIpv4(it) } ?: return null
                val port = (getAny("p", "port")?.toIntOrNull() ?: WireProtocol.DEFAULT_CONTROL_PORT)
                    .takeIf { InputGuard.isValidPort(it) } ?: return null
                val xfer = (getAny("x", "xfer")?.toIntOrNull() ?: WireProtocol.DEFAULT_TRANSFER_PORT)
                    .takeIf { InputGuard.isValidPort(it) } ?: return null
                val fp = getAny("f", "fp")?.uppercase()?.takeIf { InputGuard.isValidSha256PrefixHex(it) } ?: return null
                val token = getAny("t", "token")?.takeIf { InputGuard.isSafePairingSecret(it) } ?: return null
                PairingUri(
                    deviceId = id,
                    deviceName = InputGuard.sanitizeLabel(name, "Mac"),
                    ip = ip,
                    controlPort = port,
                    transferPort = xfer,
                    certFingerprint = fp,
                    token = token
                )
            } catch (_: Exception) {
                null
            }
        }
    }
}
