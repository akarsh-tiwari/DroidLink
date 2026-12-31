package com.droidlink.app.protocol

import android.util.Base64
import androidx.annotation.Keep
import kotlinx.serialization.KSerializer
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.encodeToJsonElement
import kotlinx.serialization.json.jsonObject
import java.net.URI
import java.net.URLDecoder
import java.nio.charset.StandardCharsets
import java.util.UUID

object DroidLinkAppMetadata {
    const val APP_VERSION: String = "3.1.0"
    const val PROTOCOL_VERSION: Int = 2
    const val PROTOCOL_MAX_VERSION: Int = 3
}

object DroidLinkPorts {
    const val PROTOCOL_VERSION: Int = 2
    const val PROTOCOL_MAX_VERSION: Int = 3
    const val WS_PORT: Int = 47921
    const val FILE_PORT: Int = 47922
    const val DISCOVERY_UDP_PORT: Int = 47923
    const val VIRTUAL_WEBCAM_PORT: Int = 47924
    const val MIRROR_STREAM_PORT: Int = 47925
    const val CHUNKED_TRANSFER_PORT: Int = 47926
    const val EXTENDED_DISPLAY_STREAM_PORT: Int = 47927
    const val TRACKPAD_UDP_PORT: Int = 47928
    const val REVERSE_AUDIO_PORT: Int = 47929
    const val MAC_REMOTE_DESKTOP_STREAM_PORT: Int = 47930
    const val USB_WS_PORT: Int = 47931
    const val USB_FILE_PORT: Int = 47932
    const val MDNS_SERVICE_TYPE: String = "_droidlink._tcp."
}

object DroidLinkCapabilities {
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
    const val IOS_COMPANION_V2 = "ios_companion_v2"
    const val ZERO_ADB_MIRROR_V3 = "zero_adb_mirror_v3"
    const val ENCRYPTED_WEBCAM_V3 = "encrypted_webcam_v3"
    const val CONTINUITY_HANDOFF_V3 = "continuity_handoff_v3"
    const val MAC_QUICK_ACTIONS_V3 = "mac_quick_actions_v3"
    const val OTP_BRIDGE_V3 = "otp_bridge_v3"
    const val FOCUS_TIMER_V3 = "focus_timer_v3"

    // v3.1.0 Capabilities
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

    val defaultFullV3: List<String> = listOf(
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
        IOS_COMPANION_V2, ZERO_ADB_MIRROR_V3, ENCRYPTED_WEBCAM_V3,
        CONTINUITY_HANDOFF_V3, MAC_QUICK_ACTIONS_V3, OTP_BRIDGE_V3, FOCUS_TIMER_V3,
        VFS_V3, DELTA_SYNC_V3, CAMERA_ROLL_LAZY_V3, QUICK_SHARE_OUTBOUND_V3,
        APK_INSTALL_V3, UNIVERSAL_CONTROL_V3, EXTENDED_DISPLAY_V3, BLE_INSTANT_HOTSPOT_V3,
        DOC_SCANNER_PDF_V3, BIOMETRIC_SUDO_SSH_V3, SINGLE_APP_MIRROR_V3, ON_DEVICE_OCR_V3,
        LIVE_WEBCAM_CONTROLS_V3, VOICE_DICTATION_V3, SMART_OTP_AUTOFILL_V3,
        BROWSER_TAB_HANDOFF_V3, MACRO_DECK_V3, PRIVACY_BLACKOUT_V3,
        CALL_AUDIO_AUTOMATION_V3, DIAGNOSTICS_HEALTH_V3, ECO_POWER_FSM_V3,
        OFFLINE_QUEUE_V3, BLE_COMPACT_15M_V3, MAC_REMOTE_DESKTOP_V3
    )

    val defaultFullV2: List<String> = defaultFullV3
}

data class SharedNegotiatedCapabilities(
    val negotiatedVersion: Int,
    val activeCapabilities: Set<String>
) {
    fun supports(capability: String): Boolean = capability in activeCapabilities
    val isV2: Boolean get() = negotiatedVersion >= 2
    val isV3: Boolean get() = negotiatedVersion >= 3
}

object SharedProtocolNegotiator {
    fun negotiate(
        localVersion: Int = DroidLinkPorts.PROTOCOL_MAX_VERSION,
        peerVersion: Int?,
        localCapabilities: Collection<String> = DroidLinkCapabilities.defaultFullV3,
        peerCapabilities: Collection<String>?
    ): SharedNegotiatedCapabilities {
        val effectivePeer = (peerVersion ?: 1).coerceAtLeast(1)
        val negotiated = minOf(localVersion, effectivePeer)
        val intersection = localCapabilities.toSet().intersect(peerCapabilities?.toSet().orEmpty())
        val filtered = when {
            negotiated < 2 -> intersection.filterNot { it.endsWith("_v2") || it.endsWith("_v3") }.toSet()
            else -> intersection
        }
        return SharedNegotiatedCapabilities(
            negotiatedVersion = negotiated,
            activeCapabilities = filtered
        )
    }
}

object MessageTypes {
    // Pairing & Session
    const val PAIR_REQUEST = "pair_request"
    const val PAIR_RESPONSE = "pair_response"
    const val PAIR_CONFIRM = "pair_confirm"
    const val PAIR_REVOKE = "pair_revoke"
    const val AUTH_HELLO = "auth_hello"
    const val AUTH_ACK = "auth_ack"
    const val PING = "ping"
    const val PONG = "pong"
    const val DEVICE_INFO = "device_info"

    // Notifications
    const val NOTIFICATION_POST = "notification_post"
    const val NOTIFICATION_UPDATE = "notification_update"
    const val NOTIFICATION_DISMISS = "notification_dismiss"
    const val NOTIFICATION_REPLY = "notification_reply"
    const val NOTIFICATION_ACTION = "notification_action"
    const val NOTIFICATION_SYNC_REQUEST = "notification_sync_request"

    // SMS / MMS
    const val SMS_THREADS_REQUEST = "sms_threads_request"
    const val SMS_THREADS_RESPONSE = "sms_threads_response"
    const val SMS_MESSAGES_REQUEST = "sms_messages_request"
    const val SMS_MESSAGES_RESPONSE = "sms_messages_response"
    const val SMS_SEND = "sms_send"
    const val SMS_SEND_RESULT = "sms_send_result"
    const val SMS_RECEIVED = "sms_received"

    // Calls
    const val CALL_STATE = "call_state"
    const val CALL_DIAL = "call_dial"
    const val CALL_ANSWER = "call_answer"
    const val CALL_DECLINE = "call_decline"
    const val CALL_END = "call_end"
    const val CALL_MUTE = "call_mute"
    const val CALL_MISSED_ALERT = "call_missed_alert"

    // Media Control
    const val MEDIA_STATE = "media_state"
    const val MEDIA_COMMAND = "media_command"

    // Presentation Remote
    const val PRESENTATION_COMMAND = "presentation_command"
    const val PRESENTATION_STATE = "presentation_state"

    // Find My Phone
    const val FIND_PHONE_RING = "find_phone_ring"
    const val FIND_PHONE_STOP = "find_phone_stop"
    const val FIND_PHONE_ACK = "find_phone_ack"

    // Clipboard
    const val CLIPBOARD_PUSH = "clipboard_push"
    const val CLIPBOARD_SYNC_REQUEST = "clipboard_sync_request"
    const val CLIPBOARD_HISTORY_RESPONSE = "clipboard_history_response"

    // File & Folder Sync
    const val FILE_OFFER = "file_offer"
    const val FILE_ACCEPT = "file_accept"
    const val FILE_REJECT = "file_reject"
    const val FILE_PROGRESS = "file_progress"
    const val FILE_COMPLETE = "file_complete"
    const val FOLDER_SYNC_MANIFEST = "folder_sync_manifest"
    const val FOLDER_SYNC_DIFF = "folder_sync_diff"

    // Auto Photo Backup
    const val PHOTO_BACKUP_STATUS = "photo_backup_status"
    const val PHOTO_BACKUP_REQUEST = "photo_backup_request"
    const val PHOTO_BACKUP_OFFER = "photo_backup_offer"
    const val PHOTO_BACKUP_ACK = "photo_backup_ack"

    // Link Open
    const val OPEN_LINK = "open_link"

    // Battery & DND
    const val BATTERY_STATUS = "battery_status"
    const val DND_STATE = "dnd_state"
    const val DND_SET = "dnd_set"

    // Webcam & Mic Signaling
    const val AV_STREAM_START = "av_stream_start"
    const val AV_STREAM_STOP = "av_stream_stop"
    const val AV_STREAM_OFFER = "av_stream_offer"
    const val AV_STREAM_ANSWER = "av_stream_answer"
    const val AV_STREAM_ICE = "av_stream_ice"
    const val AV_STREAM_CONFIG = "av_stream_config"
    const val AV_STREAM_TELEMETRY = "av_stream_telemetry"

    // BLE Proximity ("Chipkao-Transfer")
    const val PROXIMITY_HANDOFF_INTENT = "proximity_handoff_intent"
    const val PROXIMITY_HANDOFF_CONFIRM = "proximity_handoff_confirm"
    const val PROXIMITY_HANDOFF_REJECT = "proximity_handoff_reject"
    const val PROXIMITY_HANDOFF_CANCEL = "proximity_handoff_cancel"

    // Parallel Multi-Stream Chunked File Transfer v2
    const val CHUNKED_TRANSFER_OFFER = "chunked_transfer_offer"
    const val CHUNKED_TRANSFER_ACCEPT = "chunked_transfer_accept"
    const val CHUNKED_TRANSFER_PAUSE = "chunked_transfer_pause"
    const val CHUNKED_TRANSFER_RESUME = "chunked_transfer_resume"
    const val CHUNKED_TRANSFER_RESUME_QUERY = "chunked_transfer_resume_query"
    const val CHUNKED_TRANSFER_RESUME_BITMAP = "chunked_transfer_resume_bitmap"
    const val CHUNKED_TRANSFER_CHUNK_ACK = "chunked_transfer_chunk_ack"
    const val CHUNKED_TRANSFER_COMPLETE = "chunked_transfer_complete"

    // Many-to-Many Host Profile Sync
    const val HOST_PROFILE_SYNC = "host_profile_sync"
    const val HOST_PROFILE_UPDATE = "host_profile_update"

    // Phase 2 (#6): Wireless Trackpad & Keyboard
    const val TRACKPAD_START = "trackpad_start"
    const val TRACKPAD_STOP = "trackpad_stop"
    const val TRACKPAD_STATUS = "trackpad_status"
    const val TRACKPAD_PACKET = "trackpad_packet"

    // Phase 2 (#9): Reverse Audio Streaming (Mac -> Phone)
    const val REVERSE_AUDIO_START = "reverse_audio_start"
    const val REVERSE_AUDIO_STOP = "reverse_audio_stop"
    const val REVERSE_AUDIO_CONFIG = "reverse_audio_config"
    const val REVERSE_AUDIO_TELEMETRY = "reverse_audio_telemetry"

    // Phase 2 (#10): Native Virtual Mic Status & Control
    const val VIRTUAL_MIC_STATUS = "virtual_mic_status"

    // Phase 2 (#15): BLE Proximity Auto-Lock & Biometric-Gated Auto-Unlock
    const val PROXIMITY_LOCK_CONFIG = "proximity_lock_config"
    const val PROXIMITY_LOCK_STATUS = "proximity_lock_status"
    const val PROXIMITY_UNLOCK_CHALLENGE = "proximity_unlock_challenge"
    const val PROXIMITY_UNLOCK_RESPONSE = "proximity_unlock_response"

    // Phase 3 (#4 & #14): Per-App Notification Filter & Rich Notification Actions
    const val INSTALLED_APPS_REQUEST = "installed_apps_request"
    const val INSTALLED_APPS_RESPONSE = "installed_apps_response"
    const val NOTIFICATION_FILTER_SYNC = "notification_filter_sync"

    // Phase 3 (#5): Mac Dialer & Synced Call History
    const val CALL_HISTORY_REQUEST = "call_history_request"
    const val CALL_HISTORY_RESPONSE = "call_history_response"
    const val CALL_DIAL_RESULT = "call_dial_result"

    // Phase 3 (#8): Bidirectional DND / Focus Mode Sync
    const val DND_SYNC_CONFIG = "dnd_sync_config"

    // Phase 3 (#11): Low-Battery Alert & Storage Dashboard
    const val STORAGE_STATUS_REQUEST = "storage_status_request"
    const val STORAGE_STATUS_RESPONSE = "storage_status_response"
    const val LOW_BATTERY_ALERT = "low_battery_alert"

    // Phase 3 (#12): Pinned Clipboard Snippets & Cross-Device File Copy-Paste
    const val CLIPBOARD_PINNED_SYNC = "clipboard_pinned_sync"
    const val CLIPBOARD_FILE_HANDLE = "clipboard_file_handle"
    const val CLIPBOARD_FILE_PULL = "clipboard_file_pull"

    // Phase 3 (#13): Find My Mac
    const val FIND_MAC_RING = "find_mac_ring"
    const val FIND_MAC_STOP = "find_mac_stop"
    const val FIND_MAC_ACK = "find_mac_ack"

    // Phase 3 (#16): Screenshot Auto-Push
    const val SCREENSHOT_PUSH = "screenshot_push"
    const val SCREENSHOT_CONFIG = "screenshot_config"

    // Phase 3 (#18): Shared Quick Notes
    const val NOTES_SYNC_REQUEST = "notes_sync_request"
    const val NOTES_SYNC_RESPONSE = "notes_sync_response"
    const val NOTE_UPSERT = "note_upsert"
    const val NOTE_DELETE = "note_delete"

    // Phase 3 (#19): Scheduled Auto-Backup
    const val SCHEDULED_BACKUP_CONFIG = "scheduled_backup_config"
    const val SCHEDULED_BACKUP_MANIFEST_SYNC = "scheduled_backup_manifest_sync"

    // v3.0.0: Zero-ADB Hardware Screen Mirroring & Accessibility Remote Control
    const val MIRROR_START = "mirror_start"
    const val MIRROR_STOP = "mirror_stop"
    const val MIRROR_CONFIG = "mirror_config"
    const val MIRROR_STATUS = "mirror_status"
    const val MIRROR_INPUT = "mirror_input"
    const val MIRROR_FILE_DROP = "mirror_file_drop"

    // v3.0.0 Phase 2: 4-Mode Zero-Developer-Options Multi-Network & P2P ICE Signaling
    const val NETWORK_ENDPOINTS = "network_endpoints"
    const val P2P_ICE_SIGNAL = "p2p_ice_signal"

    // v3.0.0 Phase 4: Cross-Device Handoff, Mac Quick Actions, Smart 2FA OTP Bridge & Shared Focus Timer
    const val HANDOFF_ACTIVITY = "handoff_activity"
    const val HANDOFF_RESUME = "handoff_resume"
    const val MAC_ACTION_EXEC = "mac_action_exec"
    const val MAC_ACTION_RESULT = "mac_action_result"
    const val OTP_CODE_BRIDGE = "otp_code_bridge"
    const val FOCUS_TIMER_SYNC = "focus_timer_sync"

    // v3.1.0: Virtual File System (VFS)
    const val FS_LIST = "fs_list"
    const val FS_LIST_RESPONSE = "fs_list_response"
    const val FS_STAT = "fs_stat"
    const val FS_STAT_RESPONSE = "fs_stat_response"
    const val FS_THUMBNAIL = "fs_thumbnail"
    const val FS_THUMBNAIL_RESPONSE = "fs_thumbnail_response"
    const val FS_MKDIR = "fs_mkdir"
    const val FS_RENAME = "fs_rename"
    const val FS_DELETE = "fs_delete"
    const val FS_OP_RESULT = "fs_op_result"
    const val FS_RANGE_PULL = "fs_range_pull"
    const val FS_RANGE_PULL_RESPONSE = "fs_range_pull_response"
    const val FS_RANGE_PUSH = "fs_range_push"
    const val FS_RANGE_PUSH_ACK = "fs_range_push_ack"

    // v3.1.0: Delta Sync
    const val DELTA_SIG = "delta_sig"
    const val DELTA_PATCH = "delta_patch"
    const val DELTA_PATCH_ACK = "delta_patch_ack"
    const val DELTA_CONFLICT = "delta_conflict"

    // v3.1.0: Camera Roll Lazy Preview
    const val CAMERA_ROLL_LIST = "camera_roll_list"
    const val CAMERA_ROLL_LIST_RESPONSE = "camera_roll_list_response"
    const val CAMERA_ROLL_THUMB = "camera_roll_thumb"
    const val CAMERA_ROLL_THUMB_RESPONSE = "camera_roll_thumb_response"
    const val CAMERA_ROLL_FETCH = "camera_roll_fetch"
    const val CAMERA_ROLL_FETCH_RESPONSE = "camera_roll_fetch_response"

    // v3.1.0: Outbound Quick Share & APK Install
    const val QUICK_SHARE_SEND = "quick_share_send"
    const val QUICK_SHARE_STATUS = "quick_share_status"
    const val APK_INSTALL_REQUEST = "apk_install_request"
    const val APK_INSTALL_STATUS = "apk_install_status"

    // v3.1.0: Universal Control & Extended Display
    const val UC_EDGE_ENTER = "uc_edge_enter"
    const val UC_INPUT = "uc_input"
    const val UC_EDGE_EXIT = "uc_edge_exit"
    const val UC_STATE = "uc_state"
    const val EXT_DISPLAY_CONFIG = "ext_display_config"
    const val EXT_DISPLAY_STATUS = "ext_display_status"
    const val EXT_DISPLAY_TOUCH = "ext_display_touch"

    // v3.1.0: BLE Instant Hotspot, Document Scanner & PDF Markup
    const val HOTSPOT_REQUEST = "hotspot_request"
    const val HOTSPOT_STATUS = "hotspot_status"
    const val DOC_SCAN_REQUEST = "doc_scan_request"
    const val DOC_SCAN_RESULT = "doc_scan_result"
    const val PDF_MARKUP_SYNC = "pdf_markup_sync"

    // v3.1.0: Biometric sudo/SSH Challenge-Response & Single-App Mirror
    const val BIO_AUTH_CHALLENGE = "bio_auth_challenge"
    const val BIO_AUTH_RESPONSE = "bio_auth_response"
    const val SINGLE_APP_MIRROR_LAUNCH = "single_app_mirror_launch"
    const val SINGLE_APP_MIRROR_STATUS = "single_app_mirror_status"

    // v3.1.0: On-Device OCR, Live Webcam Controls & Voice Dictation
    const val OCR_REQUEST = "ocr_request"
    const val OCR_RESULT = "ocr_result"
    const val WEBCAM_CONTROL_UPDATE = "webcam_control_update"
    const val WEBCAM_CONTROL_STATE = "webcam_control_state"
    const val VOICE_DICTATION_START = "voice_dictation_start"
    const val VOICE_DICTATION_CHUNK = "voice_dictation_chunk"
    const val VOICE_DICTATION_STOP = "voice_dictation_stop"

    // v3.1.0: Smart OTP Auto-Fill, Browser Tab Handoff, Macro Deck & Privacy Blackout
    const val OTP_AUTOFILL_REQUEST = "otp_autofill_request"
    const val OTP_AUTOFILL_RESULT = "otp_autofill_result"
    const val BROWSER_TAB_HANDOFF = "browser_tab_handoff"
    const val BROWSER_TAB_ACK = "browser_tab_ack"
    const val MACRO_DECK_STATE = "macro_deck_state"
    const val MACRO_DECK_TRIGGER = "macro_deck_trigger"
    const val MACRO_DECK_RESULT = "macro_deck_result"
    const val PRIVACY_BLACKOUT_SET = "privacy_blackout_set"
    const val PRIVACY_BLACKOUT_STATUS = "privacy_blackout_status"

    // v3.1.0: Call Audio, Automation Triggers, Diagnostics & Eco Power Sync
    const val CALL_AUDIO_ROUTE = "call_audio_route"
    const val AUTOMATION_TRIGGER = "automation_trigger"
    const val AUTOMATION_RESULT = "automation_result"
    const val DIAGNOSTICS_REQUEST = "diagnostics_request"
    const val DIAGNOSTICS_REPORT = "diagnostics_report"
    const val ECO_POWER_CONFIG = "eco_power_config"
    const val ECO_POWER_STATUS = "eco_power_status"

    // v3.1.0: Mac Remote Desktop & Headless Mac mini Mode ([FEAT-23])
    const val MAC_REMOTE_DESKTOP_CONFIG = "mac_remote_desktop_config"
    const val MAC_REMOTE_DESKTOP_STATUS = "mac_remote_desktop_status"
    const val MAC_REMOTE_DESKTOP_INPUT = "mac_remote_desktop_input"

    // Error
    const val ERROR = "error"
}

@Keep
@Serializable
data class RawWireEnvelope(
    val v: Int = DroidLinkPorts.PROTOCOL_VERSION,
    val id: String = UUID.randomUUID().toString(),
    val ts: Long = System.currentTimeMillis(),
    val deviceId: String,
    val targetDeviceId: String? = null,
    val type: String,
    val payload: JsonObject = JsonObject(emptyMap())
)

object ProtocolCodec {
    val json: Json = Json {
        ignoreUnknownKeys = true
        encodeDefaults = true
        explicitNulls = true
    }

    fun <T> encodeEnvelope(
        type: String,
        deviceId: String,
        targetDeviceId: String? = null,
        payload: T,
        serializer: KSerializer<T>
    ): String {
        val payloadObj = json.encodeToJsonElement(serializer, payload).jsonObject
        val envelope = RawWireEnvelope(
            v = DroidLinkPorts.PROTOCOL_VERSION,
            id = UUID.randomUUID().toString(),
            ts = System.currentTimeMillis(),
            deviceId = deviceId,
            targetDeviceId = targetDeviceId,
            type = type,
            payload = payloadObj
        )
        return json.encodeToString(envelope)
    }

    fun decodeRaw(text: String): RawWireEnvelope {
        return json.decodeFromString(RawWireEnvelope.serializer(), text)
    }

    fun <T> decodePayload(envelope: RawWireEnvelope, serializer: KSerializer<T>): T {
        return json.decodeFromJsonElement(serializer, envelope.payload)
    }
}

// MARK: - Compact QR Payload

@Keep
@Serializable
data class CompactQRPayload(
    val v: Int = DroidLinkPorts.PROTOCOL_VERSION,
    val id: String,
    val n: String,
    val h: List<String>,
    val p: Int = DroidLinkPorts.WS_PORT,
    val fp: String,
    val t: String
) {
    fun encodeURI(): String {
        val raw = ProtocolCodec.json.encodeToString(serializer(), this)
        val encoded = Base64.encodeToString(
            raw.toByteArray(Charsets.UTF_8),
            Base64.URL_SAFE or Base64.NO_WRAP or Base64.NO_PADDING
        )
        return "dl2://$encoded"
    }

    companion object {
        fun decodeURI(uri: String): CompactQRPayload {
            val trimmed = uri.trim()
            require(trimmed.startsWith("dl2://", ignoreCase = true)) { "Invalid DroidLink QR scheme" }
            val b64 = trimmed.substring(6)
            val decodedBytes = decodeBase64UrlCompat(b64)
            return ProtocolCodec.json.decodeFromString(
                serializer(),
                String(decodedBytes, Charsets.UTF_8)
            )
        }

        internal fun decodeBase64UrlCompat(b64: String): ByteArray {
            val normalized = b64.trim()
                .replace('-', '+')
                .replace('_', '/')
            val padded = when (normalized.length % 4) {
                2 -> "$normalized=="
                3 -> "$normalized="
                else -> normalized
            }
            return try {
                java.util.Base64.getDecoder().decode(padded)
            } catch (_: Throwable) {
                Base64.decode(b64, Base64.URL_SAFE or Base64.NO_WRAP or Base64.NO_PADDING)
            }
        }
    }
}

/**
 * Unified pairing invitation accepting both compact `dl2://` Base64URL QR payloads
 * and legacy `droidlink://pair` / `macconnect://pair` URIs in one deterministic pipeline ([FIX-2]).
 */
@Keep
data class DroidLinkPairingInvitation(
    val protocolVersion: Int,
    val deviceId: String,
    val deviceName: String,
    val hosts: List<String>,
    val wsPort: Int = DroidLinkPorts.WS_PORT,
    val filePort: Int = DroidLinkPorts.FILE_PORT,
    val certFingerprint: String,
    val pairingToken: String
) {
    val primaryHost: String? get() = hosts.firstOrNull { it.isNotBlank() }

    companion object {
        fun parse(rawUri: String): DroidLinkPairingInvitation? {
            val trimmed = rawUri.trim()
            if (trimmed.isEmpty()) return null

            if (trimmed.startsWith("dl2://", ignoreCase = true)) {
                return runCatching {
                    val compact = CompactQRPayload.decodeURI(trimmed)
                    val cleanHosts = compact.h.map { it.trim() }.filter { it.isNotEmpty() }.distinct()
                    if (compact.id.isBlank() || cleanHosts.isEmpty() || compact.t.isBlank()) return null
                    DroidLinkPairingInvitation(
                        protocolVersion = compact.v.coerceIn(1, DroidLinkPorts.PROTOCOL_MAX_VERSION),
                        deviceId = compact.id,
                        deviceName = compact.n.ifBlank { "Mac" },
                        hosts = cleanHosts,
                        wsPort = compact.p.takeIf { it in 1024..65535 } ?: DroidLinkPorts.WS_PORT,
                        filePort = DroidLinkPorts.FILE_PORT,
                        certFingerprint = compact.fp.uppercase().replace(":", "").replace(" ", ""),
                        pairingToken = compact.t
                    )
                }.getOrNull()
            }

            return runCatching {
                val uri = URI(trimmed)
                val scheme = uri.scheme?.lowercase() ?: return null
                if (scheme != "droidlink" && scheme != "macconnect") return null
                if (!uri.host.equals("pair", ignoreCase = true)) return null
                val rawQuery = uri.rawQuery ?: return null
                val params = LinkedHashMap<String, String>()
                for (pair in rawQuery.split("&")) {
                    val idx = pair.indexOf('=')
                    if (idx <= 0) continue
                    val k = URLDecoder.decode(pair.substring(0, idx), StandardCharsets.UTF_8.name())
                    val v = URLDecoder.decode(pair.substring(idx + 1), StandardCharsets.UTF_8.name())
                    params[k] = v
                }
                fun getAny(vararg keys: String): String? =
                    keys.firstNotNullOfOrNull { params[it]?.takeIf { v -> v.isNotBlank() } }

                val deviceId = getAny("d", "id") ?: return null
                val name = getAny("n", "name") ?: "Mac"
                val hostRaw = getAny("i", "ip", "h") ?: return null
                val hosts = hostRaw.split(",").map { it.trim() }.filter { it.isNotEmpty() }.distinct()
                if (hosts.isEmpty()) return null
                val wsPort = (getAny("p", "port")?.toIntOrNull() ?: DroidLinkPorts.WS_PORT)
                    .takeIf { it in 1024..65535 } ?: return null
                val filePort = (getAny("x", "xfer")?.toIntOrNull() ?: DroidLinkPorts.FILE_PORT)
                    .takeIf { it in 1024..65535 } ?: return null
                val fp = getAny("f", "fp")?.uppercase()?.replace(":", "")?.replace(" ", "") ?: return null
                val token = getAny("t", "token") ?: return null
                val version = getAny("v")?.toIntOrNull() ?: DroidLinkPorts.PROTOCOL_VERSION

                DroidLinkPairingInvitation(
                    protocolVersion = version.coerceIn(1, DroidLinkPorts.PROTOCOL_MAX_VERSION),
                    deviceId = deviceId,
                    deviceName = name,
                    hosts = hosts,
                    wsPort = wsPort,
                    filePort = filePort,
                    certFingerprint = fp,
                    pairingToken = token
                )
            }.getOrNull()
        }
    }
}

// MARK: - Pairing & Session Payloads

@Keep
@Serializable
data class PairRequestPayload(
    val deviceId: String,
    val deviceName: String,
    val deviceModel: String,
    val platform: String = "android",
    val osVersion: String,
    val appVersion: String,
    val certFingerprint: String,
    val certPem: String,
    val pairingToken: String,
    val wsPort: Int = DroidLinkPorts.WS_PORT,
    val filePort: Int = DroidLinkPorts.FILE_PORT,
    val replaceExisting: Boolean = true
)

@Keep
@Serializable
data class PairResponsePayload(
    val accepted: Boolean,
    val deviceId: String,
    val deviceName: String,
    val deviceModel: String,
    val platform: String,
    val certFingerprint: String,
    val certPem: String,
    val wsPort: Int = DroidLinkPorts.WS_PORT,
    val filePort: Int = DroidLinkPorts.FILE_PORT,
    val reason: String? = null
)

@Keep
@Serializable
data class PairConfirmPayload(
    val deviceId: String,
    val paired: Boolean,
    val certFingerprint: String
)

@Keep
@Serializable
data class PairRevokePayload(
    val reason: String = "Revoked by peer"
)

@Keep
@Serializable
data class AuthHelloPayload(
    val protocolVersion: Int = DroidLinkPorts.PROTOCOL_VERSION,
    val deviceId: String,
    val deviceName: String,
    val deviceModel: String,
    val platform: String = "android",
    val osVersion: String,
    val appVersion: String,
    val certFingerprint: String,
    val capabilities: List<String>,
    val minProtocolVersion: Int? = DroidLinkPorts.PROTOCOL_VERSION,
    val maxProtocolVersion: Int? = DroidLinkPorts.PROTOCOL_MAX_VERSION,
    val ecoPowerProfile: String? = null
)

@Keep
@Serializable
data class AuthAckPayload(
    val protocolVersion: Int = DroidLinkPorts.PROTOCOL_VERSION,
    val authenticated: Boolean,
    val deviceId: String,
    val deviceName: String,
    val platform: String? = null,
    val negotiatedCapabilities: List<String> = emptyList(),
    val reason: String? = null,
    val requiresRepair: Boolean = false,
    val minProtocolVersion: Int? = null,
    val maxProtocolVersion: Int? = null,
    val ecoPowerProfile: String? = null
)

@Serializable
data class PingPayload(
    val seq: Int
)

@Serializable
data class PongPayload(
    val seq: Int,
    val echoTs: Long
)

@Serializable
data class DeviceInfoPayload(
    val deviceId: String,
    val deviceName: String,
    val deviceModel: String,
    val platform: String,
    val osVersion: String,
    val ipAddresses: List<String>,
    val wsPort: Int,
    val filePort: Int,
    val transportMode: String
)

// MARK: - Notification Payloads

@Serializable
data class NotificationActionItem(
    val id: String,
    val title: String,
    val isReply: Boolean,
    val semanticAction: String? = null // "reply", "mark_read", "archive", "delete", "custom"
)

@Serializable
data class NotificationPostPayload(
    val key: String,
    val packageName: String,
    val appName: String,
    val title: String,
    val text: String,
    val subText: String? = null,
    val bigText: String? = null,
    val timestamp: Long,
    val canReply: Boolean,
    val replyActionLabel: String? = null,
    val isOngoing: Boolean = false,
    val category: String? = null,
    val groupKey: String? = null,
    val appIconBase64: String? = null,
    val actions: List<NotificationActionItem> = emptyList()
)

@Serializable
data class NotificationDismissPayload(
    val key: String,
    val packageName: String? = null
)

@Serializable
data class NotificationReplyPayload(
    val key: String,
    val actionId: String? = null,
    val replyText: String
)

@Serializable
data class NotificationActionPayload(
    val key: String,
    val actionId: String
)

@Serializable
data class NotificationSyncRequestPayload(
    val includeIcons: Boolean = true
)

// MARK: - SMS / MMS Payloads

@Serializable
data class SmsThreadsRequestPayload(
    val limit: Int = 40,
    val offset: Int = 0
)

@Serializable
data class SmsThreadItem(
    val threadId: String,
    val addresses: List<String>,
    val contactName: String? = null,
    val snippet: String,
    val timestamp: Long,
    val unreadCount: Int,
    val isMms: Boolean
)

@Serializable
data class SmsThreadsResponsePayload(
    val threads: List<SmsThreadItem>
)

@Serializable
data class SmsMessagesRequestPayload(
    val threadId: String,
    val limit: Int = 80,
    val beforeTimestamp: Long? = null
)

@Serializable
data class SmsMessageItem(
    val messageId: String,
    val threadId: String,
    val address: String,
    val contactName: String? = null,
    val body: String,
    val timestamp: Long,
    val isIncoming: Boolean,
    val isMms: Boolean,
    val status: String,
    val attachmentMimeTypes: List<String> = emptyList()
)

@Serializable
data class SmsMessagesResponsePayload(
    val threadId: String,
    val messages: List<SmsMessageItem>
)

@Serializable
data class SmsSendPayload(
    val requestId: String,
    val address: String,
    val body: String,
    val threadId: String? = null,
    val simSlot: Int? = null
)

@Serializable
data class SmsSendResultPayload(
    val requestId: String,
    val success: Boolean,
    val messageId: String? = null,
    val threadId: String? = null,
    val errorMessage: String? = null
)

// MARK: - Call Payloads

@Serializable
data class CallStatePayload(
    val callId: String,
    val state: String,
    val phoneNumber: String,
    val contactName: String? = null,
    val isIncoming: Boolean,
    val startedAt: Long? = null,
    val isMuted: Boolean = false
)

@Serializable
data class CallDialPayload(
    val phoneNumber: String,
    val simSlot: Int? = null,
    val confirmed: Boolean = true
)

@Serializable
data class CallAnswerPayload(
    val callId: String? = null
)

@Serializable
data class CallDeclinePayload(
    val callId: String? = null,
    val rejectSms: String? = null
)

@Serializable
data class CallEndPayload(
    val callId: String? = null
)

@Serializable
data class CallMutePayload(
    val muted: Boolean
)

@Serializable
data class CallMissedAlertPayload(
    val callId: String,
    val phoneNumber: String,
    val contactName: String? = null,
    val timestamp: Long
)

// MARK: - Media, Presentation, Find My Phone, Clipboard, Files, Photo Backup, Link, Battery/DND, AV

@Serializable
data class MediaStatePayload(
    val isPlaying: Boolean,
    val title: String,
    val artist: String,
    val album: String,
    val appName: String,
    val positionMs: Long,
    val durationMs: Long,
    val volumePercent: Int,
    val artworkBase64: String? = null
)

@Serializable
data class MediaCommandPayload(
    val command: String,
    val value: Long? = null
)

@Serializable
data class PresentationCommandPayload(
    val action: String,
    val normX: Double? = null,
    val normY: Double? = null
)

@Serializable
data class PresentationStatePayload(
    val active: Boolean,
    val appName: String,
    val slideIndex: Int? = null,
    val totalSlides: Int? = null,
    val speakerNotes: String? = null
)

@Serializable
data class FindPhoneRingPayload(
    val durationSeconds: Int,
    val maxVolume: Boolean,
    val flashTorch: Boolean,
    val message: String? = null
)

@Serializable
data class FindPhoneStopPayload(
    val reason: String? = null
)

@Serializable
data class FindPhoneAckPayload(
    val ringing: Boolean,
    val batteryLevel: Int? = null
)

@Serializable
data class ClipboardPushPayload(
    val entryId: String,
    val mimeType: String,
    val text: String? = null,
    val imageBase64: String? = null,
    val timestamp: Long,
    val sourceApp: String? = null
)

@Serializable
data class ClipboardSyncRequestPayload(
    val limit: Int = 25
)

@Serializable
data class ClipboardHistoryResponsePayload(
    val entries: List<ClipboardPushPayload>
)

@Serializable
data class FileOfferPayload(
    val transferId: String,
    val fileName: String,
    val relativePath: String? = null,
    val mimeType: String,
    val sizeBytes: Long,
    val sha256: String,
    val filePort: Int = DroidLinkPorts.FILE_PORT,
    val batchId: String? = null
)

@Serializable
data class FileAcceptPayload(
    val transferId: String,
    val resumeOffset: Long = 0
)

@Serializable
data class FileRejectPayload(
    val transferId: String,
    val reason: String
)

@Serializable
data class FileProgressPayload(
    val transferId: String,
    val bytesTransferred: Long,
    val totalBytes: Long
)

@Serializable
data class FileCompletePayload(
    val transferId: String,
    val success: Boolean,
    val savedPath: String? = null,
    val sha256: String? = null,
    val errorMessage: String? = null
)

@Serializable
data class FolderSyncFileEntry(
    val relativePath: String,
    val sizeBytes: Long,
    val modifiedMs: Long,
    val sha256: String,
    val deleted: Boolean = false
)

@Serializable
data class FolderSyncManifestPayload(
    val syncRootId: String,
    val rootName: String,
    val files: List<FolderSyncFileEntry>
)

@Serializable
data class FolderSyncDiffPayload(
    val syncRootId: String,
    val requestedPaths: List<String>,
    val deletePaths: List<String>
)

@Serializable
data class PhotoBackupStatusPayload(
    val enabled: Boolean,
    val pendingCount: Int,
    val backedUpCount: Int,
    val lastBackupTimestamp: Long? = null,
    val wifiOnly: Boolean = true
)

@Serializable
data class PhotoBackupRequestPayload(
    val sinceTimestamp: Long? = null,
    val maxItems: Int = 50
)

@Serializable
data class PhotoBackupOfferPayload(
    val mediaId: String,
    val transferId: String,
    val fileName: String,
    val mimeType: String,
    val sizeBytes: Long,
    val takenAt: Long,
    val sha256: String,
    val bucketName: String
)

@Serializable
data class PhotoBackupAckPayload(
    val mediaId: String,
    val transferId: String,
    val alreadyExists: Boolean,
    val accepted: Boolean
)

@Serializable
data class OpenLinkPayload(
    val url: String,
    val title: String? = null,
    val openInBackground: Boolean = false
)

@Serializable
data class BatteryStatusPayload(
    val levelPercent: Int,
    val isCharging: Boolean,
    val isPowerSave: Boolean,
    val temperatureC: Double? = null,
    val estimatedMinutesRemaining: Int? = null
)

@Serializable
data class DndStatePayload(
    val enabled: Boolean,
    val mode: String,
    val untilTimestamp: Long? = null
)

@Serializable
data class DndSetPayload(
    val enabled: Boolean,
    val mode: String,
    val durationMinutes: Int? = null
)

@Serializable
data class AvStreamStartPayload(
    val sessionId: String,
    val video: Boolean = true,
    val audio: Boolean = true,
    val cameraFacing: String = "back",
    val width: Int = 1280,
    val height: Int = 720,
    val fps: Int = 30,
    val bitrateKbps: Int = 3500,
    val resolutionPreset: String = if (height >= 1080) "1080p" else "720p",
    val pixelFormat: String = "h264",
    val orientationDegrees: Int = 0,
    val framingVersion: Int = 2
)

@Serializable
data class AvStreamStopPayload(
    val sessionId: String,
    val reason: String? = null
)

@Serializable
data class AvStreamSdpPayload(
    val sessionId: String,
    val sdp: String
)

@Serializable
data class AvStreamIcePayload(
    val sessionId: String,
    val sdpMid: String,
    val sdpMLineIndex: Int,
    val candidate: String
)

@Serializable
data class AvStreamConfigPayload(
    val sessionId: String,
    val cameraFacing: String? = null,
    val torchEnabled: Boolean? = null,
    val zoomRatio: Double? = null,
    val micMuted: Boolean? = null,
    val resolutionPreset: String? = null,
    val orientationDegrees: Int? = null,
    val fps: Int? = null,
    val exposureCompensation: Int? = null,
    val focusNormX: Double? = null,
    val focusNormY: Double? = null,
    val orientationLocked: Boolean? = null
)

@Serializable
data class AvStreamTelemetryPayload(
    val sessionId: String,
    val width: Int = 1280,
    val height: Int = 720,
    val fps: Double = 30.0,
    val actualFps: Int = fps.toInt(),
    val bitrateKbps: Int = 0,
    val droppedFrames: Int = 0,
    val orientationDegrees: Int = 0,
    val cameraFacing: String = "back",
    val codecName: String = "H.264",
    val extensionStatus: String = "active"
)

@Serializable
data class ProximityHandoffIntentPayload(
    val handoffId: String,
    val ephemeralTokenHex: String,
    val rssiDbm: Int,
    val payloadKind: String = "file",
    val summaryTitle: String = "",
    val previewTitle: String = summaryTitle,
    val itemCount: Int = 1,
    val totalBytes: Long = 0L
)

@Serializable
data class ProximityHandoffConfirmPayload(
    val handoffId: String,
    val accepted: Boolean = true,
    val transferId: String? = null,
    val transferSessionId: String? = null,
    val reason: String? = null
) {
    val effectiveTransferId: String?
        get() = transferId ?: transferSessionId
}

@Serializable
data class ProximityHandoffRejectPayload(
    val handoffId: String,
    val reason: String? = null
)

@Serializable
data class ProximityHandoffCancelPayload(
    val handoffId: String,
    val reason: String? = null
)

@Serializable
data class ChunkDescriptorPayload(
    val chunkIndex: Int,
    val offsetBytes: Long,
    val lengthBytes: Int,
    val sha256: String
)

@Serializable
data class ChunkedTransferOfferPayload(
    val transferId: String,
    val fileName: String,
    val mimeType: String,
    val totalBytes: Long,
    val chunkSizeBytes: Int,
    val totalChunks: Int,
    val fileSha256: String,
    val parallelStreams: Int = 4,
    val dataPort: Int = 47926,
    val transferPort: Int = dataPort,
    val senderName: String = "",
    val sessionSecret: String = "",
    val chunks: List<ChunkDescriptorPayload> = emptyList(),
    val relativePath: String? = null
)

@Serializable
data class ChunkedTransferAcceptPayload(
    val transferId: String,
    val accepted: Boolean,
    val verifiedChunkIndices: List<Int> = emptyList(),
    val dataPort: Int = 47926,
    val transferPort: Int = dataPort,
    val maxParallelStreams: Int = 4,
    val parallelStreams: Int = maxParallelStreams,
    val reason: String? = null
)

@Serializable
data class ChunkedTransferPausePayload(
    val transferId: String,
    val paused: Boolean = true,
    val reason: String? = null
)

@Serializable
data class ChunkedTransferResumeQueryPayload(
    val transferId: String
)

@Serializable
data class ChunkedTransferResumeBitmapPayload(
    val transferId: String,
    val verifiedChunkIndices: List<Int> = emptyList(),
    val totalChunks: Int = 0,
    val bytesVerifiedTotal: Long = 0L
)

@Serializable
data class ChunkedTransferPauseResumePayload(
    val transferId: String,
    val reason: String? = null,
    val verifiedChunkIndices: List<Int> = emptyList()
)

@Serializable
data class ChunkedTransferChunkAckPayload(
    val transferId: String,
    val chunkIndex: Int,
    val sha256: String = "",
    val verified: Boolean = true,
    val bytesVerifiedTotal: Long = 0L
)

@Serializable
data class ChunkedTransferCompletePayload(
    val transferId: String,
    val success: Boolean,
    val fileSha256: String = "",
    val savedPath: String? = null,
    val errorMessage: String? = null
)

@Serializable
data class HostProfileSyncPayload(
    val deviceId: String,
    val friendlyLabel: String,
    val mdnsHostname: String? = null,
    val connectionPriority: Int = 0,
    val priority: Int? = null
) {
    val effectivePriority: Int
        get() = priority ?: connectionPriority
}

@Serializable
data class TrackpadStartPayload(
    val udpPort: Int = DroidLinkPorts.TRACKPAD_UDP_PORT,
    val sensitivity: Double = 1.35,
    val naturalScroll: Boolean = true
)

@Serializable
data class TrackpadStopPayload(
    val reason: String? = null
)

@Serializable
data class TrackpadStatusPayload(
    val active: Boolean,
    val accessibilityGranted: Boolean,
    val udpPort: Int = DroidLinkPorts.TRACKPAD_UDP_PORT,
    val lastRttMs: Int? = null,
    val guidanceMessage: String? = null
)

@Serializable
data class TrackpadPacketFallbackPayload(
    val binaryBase64: String,
    val seq: Int = 0
)

@Serializable
data class ReverseAudioStartPayload(
    val sessionId: String,
    val targetHost: String,
    val targetUdpPort: Int = DroidLinkPorts.REVERSE_AUDIO_PORT,
    val preferredCodec: String = "opus", // "opus" or "pcm16"
    val sampleRateHz: Int = 48_000,
    val channels: Int = 2,
    val frameDurationMs: Int = 10,
    val jitterTargetMs: Int = 30
)

@Serializable
data class ReverseAudioStopPayload(
    val sessionId: String,
    val reason: String? = null
)

@Serializable
data class ReverseAudioConfigPayload(
    val sessionId: String,
    val volume: Double? = null,
    val muted: Boolean? = null,
    val jitterTargetMs: Int? = null
)

@Serializable
data class ReverseAudioTelemetryPayload(
    val sessionId: String,
    val codec: String,
    val sampleRateHz: Int = 48_000,
    val channels: Int = 2,
    val bitrateKbps: Int = 0,
    val jitterMs: Double = 0.0,
    val droppedPackets: Int = 0,
    val screenCaptureGranted: Boolean = true
)

@Serializable
data class VirtualMicStatusPayload(
    val driverInstalled: Boolean,
    val coreAudioRegistered: Boolean,
    val deviceName: String = "DroidLink Virtual Mic",
    val isStreamingAudio: Boolean = false,
    val sampleRateHz: Int = 48_000
)

@Serializable
data class ProximityLockConfigPayload(
    val autoLockEnabled: Boolean = false,
    val autoUnlockEnabled: Boolean = false,
    val nearThresholdDbm: Double = -58.0,
    val farThresholdDbm: Double = -76.0,
    val awayGraceSeconds: Int = 10,
    val requireBiometricForUnlock: Boolean = true
)

@Serializable
data class ProximityLockStatusPayload(
    val state: String, // "unknown", "present", "away_grace", "locked_away", "unlock_pending"
    val rawRssiDbm: Int? = null,
    val filteredRssiDbm: Double? = null,
    val awayCountdownSeconds: Int = 0,
    val macScreenLocked: Boolean = false,
    val keychainUnlockConfigured: Boolean = false
)

@Serializable
data class ProximityUnlockChallengePayload(
    val challengeId: String,
    val nonceHex: String,
    val macDeviceId: String,
    val macName: String,
    val issuedAtMs: Long,
    val expiresAtMs: Long,
    val requireBiometric: Boolean = true
)

@Serializable
data class ProximityUnlockResponsePayload(
    val challengeId: String,
    val approved: Boolean,
    val biometricVerified: Boolean,
    val hmacSignatureHex: String = "",
    val respondedAtMs: Long = System.currentTimeMillis(),
    val reason: String? = null
)

// MARK: - Phase 3 Payloads (Productivity & Sync)

@Serializable
data class InstalledAppInfo(
    val packageName: String,
    val appName: String,
    val allowed: Boolean = true,
    val iconBase64: String? = null,
    val updatedAtMs: Long = 0L
)

@Serializable
data class InstalledAppsRequestPayload(
    val includeIcons: Boolean = true
)

@Serializable
data class InstalledAppsResponsePayload(
    val apps: List<InstalledAppInfo>
)

@Serializable
data class NotificationFilterRule(
    val packageName: String,
    val allowed: Boolean,
    val updatedAtMs: Long = System.currentTimeMillis()
)

@Serializable
data class NotificationFilterSyncPayload(
    val rules: List<NotificationFilterRule>,
    val replaceAll: Boolean = false
)

@Serializable
data class CallHistoryRequestPayload(
    val limit: Int = 50,
    val offset: Int = 0
)

@Serializable
data class CallHistoryEntry(
    val callId: String,
    val phoneNumber: String,
    val contactName: String? = null,
    val callType: String, // "incoming", "outgoing", "missed", "rejected"
    val timestamp: Long,
    val durationSeconds: Long = 0L
)

@Serializable
data class CallHistoryResponsePayload(
    val entries: List<CallHistoryEntry>,
    val offset: Int = 0,
    val limit: Int = 50,
    val hasMore: Boolean = false,
    val permissionGranted: Boolean = true
)

@Serializable
data class CallDialResultPayload(
    val phoneNumber: String,
    val accepted: Boolean,
    val awaitingConfirmation: Boolean = false,
    val permissionMissing: Boolean = false,
    val message: String? = null
)

@Serializable
data class DndSyncConfigPayload(
    val direction: String = "bidirectional" // "bidirectional", "phone_to_mac", "mac_to_phone", "off"
)

@Serializable
data class StorageStatusRequestPayload(
    val includeMediaEstimate: Boolean = true
)

@Serializable
data class StorageStatusPayload(
    val internalTotalBytes: Long,
    val internalUsedBytes: Long,
    val internalFreeBytes: Long,
    val externalTotalBytes: Long = 0L,
    val externalUsedBytes: Long = 0L,
    val externalFreeBytes: Long = 0L,
    val photosMediaBytes: Long = 0L,
    val batteryLevelPercent: Int = 100,
    val isCharging: Boolean = false,
    val batteryHealth: String = "good",
    val temperatureC: Double? = null,
    val lowBatteryThresholdPercent: Int = 15,
    val sampledAtMs: Long = System.currentTimeMillis()
)

@Serializable
data class LowBatteryAlertPayload(
    val levelPercent: Int,
    val thresholdPercent: Int = 15,
    val isCharging: Boolean = false,
    val temperatureC: Double? = null,
    val cycleId: String,
    val timestampMs: Long = System.currentTimeMillis()
)

@Serializable
data class PinnedSnippetItem(
    val snippetId: String,
    val title: String,
    val text: String,
    val updatedAtMs: Long,
    val isDeleted: Boolean = false
)

@Serializable
data class ClipboardPinnedSyncPayload(
    val snippets: List<PinnedSnippetItem>,
    val fullSync: Boolean = false
)

@Serializable
data class ClipboardFileHandlePayload(
    val handleId: String,
    val fileName: String,
    val mimeType: String,
    val sizeBytes: Long,
    val sha256: String,
    val sourcePlatform: String, // "macos" or "android"
    val createdAtMs: Long = System.currentTimeMillis()
)

@Serializable
data class ClipboardFilePullPayload(
    val handleId: String,
    val transferId: String? = null
)

@Serializable
data class FindMacRingPayload(
    val durationSeconds: Int = 45,
    val overrideMute: Boolean = true,
    val message: String? = "Find My Mac triggered from Android"
)

@Serializable
data class FindMacStopPayload(
    val reason: String? = null
)

@Serializable
data class FindMacAckPayload(
    val ringing: Boolean,
    val previousVolumePercent: Int? = null,
    val wasMuted: Boolean? = null
)

@Serializable
data class ScreenshotPushPayload(
    val screenshotId: String,
    val fileName: String,
    val mimeType: String = "image/png",
    val sizeBytes: Long,
    val timestampMs: Long,
    val previewBase64: String? = null,
    val imageBase64: String? = null,
    val transferId: String? = null,
    val autoCopyToClipboard: Boolean = true
)

@Serializable
data class ScreenshotConfigPayload(
    val enabled: Boolean = true,
    val autoCopyToClipboard: Boolean = true
)

@Serializable
data class QuickNoteItem(
    val noteId: String,
    val title: String,
    val bodyMarkdown: String,
    val updatedAtMs: Long,
    val createdAtMs: Long = updatedAtMs,
    val isPinned: Boolean = false,
    val isDeleted: Boolean = false,
    val authorDeviceId: String = ""
)

@Serializable
data class NotesSyncRequestPayload(
    val sinceTimestampMs: Long? = null
)

@Serializable
data class NotesSyncResponsePayload(
    val notes: List<QuickNoteItem>
)

@Serializable
data class NoteUpsertPayload(
    val note: QuickNoteItem
)

@Serializable
data class NoteDeletePayload(
    val noteId: String,
    val deletedAtMs: Long = System.currentTimeMillis()
)

@Serializable
data class ScheduledBackupConfigPayload(
    val enabled: Boolean = false,
    val windowStartHour: Int = 23,
    val windowStartMinute: Int = 0,
    val windowEndHour: Int = 6,
    val windowEndMinute: Int = 0,
    val wifiOnly: Boolean = true,
    val requiresCharging: Boolean = true,
    val includePhotos: Boolean = true,
    val includeFolders: Boolean = true
)

@Serializable
data class BackupManifestEntryPayload(
    val mediaKey: String,
    val fileName: String,
    val relativePath: String,
    val sha256: String,
    val sizeBytes: Long,
    val modifiedMs: Long,
    val backedUpAtMs: Long
)

@Serializable
data class ScheduledBackupManifestSyncPayload(
    val entries: List<BackupManifestEntryPayload>,
    val totalBackedUpCount: Int = entries.size,
    val lastRunTimestampMs: Long? = null
)

@Serializable
data class MirrorStartPayload(
    val streamPort: Int = DroidLinkPorts.MIRROR_STREAM_PORT,
    val maxWidth: Int = 1080,
    val maxHeight: Int = 2400,
    val fps: Int = 60,
    val bitrateBps: Int = 8_000_000,
    val includeAudio: Boolean = false,
    val targetHost: String? = null
)

@Serializable
data class MirrorStopPayload(
    val reason: String? = null
)

@Serializable
data class MirrorConfigPayload(
    val bitrateBps: Int? = null,
    val fps: Int? = null,
    val requestKeyFrame: Boolean = false,
    val includeAudio: Boolean? = null,
    val scaleMode: String? = null,
    val rotationOverrideDeg: Int? = null
)

@Serializable
data class MirrorStatusPayload(
    val active: Boolean,
    val width: Int = 0,
    val height: Int = 0,
    val rotationDegrees: Int = 0,
    val fps: Double = 0.0,
    val accessibilityReady: Boolean = false,
    val encryptedTls: Boolean = true,
    val message: String? = null,
    val audioActive: Boolean = false,
    val targetFps: Int = 60,
    val bitrateBps: Int = 8_000_000
)

@Serializable
data class MirrorInputPayload(
    /** "tap", "touch_down", "touch_move", "touch_up", "swipe", "scroll", "text", "global_action", "key" */
    val action: String,
    /** Normalized [0.0, 1.0] X coordinate in active stream orientation */
    val normX: Double = 0.0,
    /** Normalized [0.0, 1.0] Y coordinate in active stream orientation */
    val normY: Double = 0.0,
    /** Optional end coordinate for swipe/drag gestures */
    val endNormX: Double? = null,
    /** Optional end coordinate for swipe/drag gestures */
    val endNormY: Double? = null,
    /** Scroll delta or duration in ms */
    val deltaX: Double = 0.0,
    val deltaY: Double = 0.0,
    val durationMs: Long = 80L,
    /** Text to inject or global action name ("back", "home", "recents", "notifications", "quick_settings", "lock", "screenshot") */
    val text: String? = null,
    val globalAction: String? = null
)

@Serializable
data class MirrorFileDropPayload(
    val fileNames: List<String>,
    val totalBytes: Long = 0L,
    val normX: Double = 0.5,
    val normY: Double = 0.5
)

@Serializable
data class NetworkEndpointDescriptor(
    /** "usb_tethering", "wifi_lan", "hotspot", "mesh_vpn", "p2p_ice" */
    val mode: String,
    val host: String,
    val port: Int = DroidLinkPorts.WS_PORT,
    val priority: Int = 100,
    val interfaceName: String? = null
)

@Serializable
data class NetworkEndpointsPayload(
    val endpoints: List<NetworkEndpointDescriptor>,
    val activeMode: String,
    val stunReflexiveIp: String? = null,
    val stunReflexivePort: Int? = null
)

@Serializable
data class P2pIceSignalPayload(
    val sessionId: String,
    /** "offer", "answer", "candidate", "punch_ack" */
    val kind: String,
    val candidateIp: String? = null,
    val candidatePort: Int? = null,
    val ufrag: String? = null,
    val keyMaterialB64: String? = null
)

@Serializable
data class HandoffActivityPayload(
    val activityId: String,
    /** "browser_url", "quick_note", "text_draft" */
    val kind: String = "browser_url",
    val title: String,
    val url: String? = null,
    val textSnippet: String? = null,
    val sourceDeviceName: String = "Android",
    val sourcePlatform: String = "android",
    val expiresAtMs: Long = System.currentTimeMillis() + 300_000L
)

@Serializable
data class HandoffResumePayload(
    val activityId: String,
    val accepted: Boolean = true,
    val targetPlatform: String = "macos"
)

@Serializable
data class MacActionExecPayload(
    val actionId: String,
    /** Allowlisted actions only: "lock_screen", "sleep_display", "toggle_caffeine", "capture_screenshot", "toggle_mute", "toggle_dark_mode", "open_clipboard_url" */
    val actionKind: String,
    val argument: String? = null
)

@Serializable
data class MacActionResultPayload(
    val actionId: String,
    val actionKind: String,
    val success: Boolean,
    val message: String,
    val caffeineActive: Boolean? = null,
    val muted: Boolean? = null,
    val darkModeEnabled: Boolean? = null
)

@Serializable
data class OtpCodeBridgePayload(
    val otpId: String,
    val code: String,
    val sender: String,
    val appName: String = "Messages",
    val receivedAtMs: Long = System.currentTimeMillis(),
    val expiresAtMs: Long = System.currentTimeMillis() + 90_000L
)

@Serializable
data class FocusTimerSyncPayload(
    val sessionId: String,
    val label: String = "Deep Focus",
    /** "idle", "focus", "short_break", "long_break" */
    val phase: String = "focus",
    val durationSeconds: Int = 1500,
    val remainingSeconds: Int = 1500,
    val isRunning: Boolean = false,
    val updatedAtMs: Long = System.currentTimeMillis(),
    val autoDndEnabled: Boolean = true
)

@Serializable
data class ErrorPayload(
    val code: String,
    val message: String,
    val relatedMessageId: String? = null
)

// MARK: - Transport Routing Contract

interface DroidLinkTransportRouter {
    val localDeviceId: String
    suspend fun <T> send(
        type: String,
        payload: T,
        serializer: KSerializer<T>,
        targetDeviceId: String? = null
    )
}

interface DroidLinkFeatureModule {
    val handledTypes: Set<String>
    suspend fun handle(envelope: RawWireEnvelope)
}
