// Built with DroidLink by Vaibhav Tripathi.

import CryptoKit
import Foundation

public enum DroidLinkAppMetadata {
    public static let appVersion: String = "3.1.0"
    public static let protocolVersion: Int = 2
    public static let protocolMaxVersion: Int = 3
    public static let attributionLine: String = "Built with DroidLink by Vaibhav Tripathi"
    public static let commercialAttributionLine: String = "Powered by DroidLink — Created by Vaibhav Tripathi"
    public static let iosAppGroupIdentifier: String = "group.com.droidlink.ios.shared"
    public static let iosPhotoBackupTaskIdentifier: String = "com.droidlink.ios.photo-backup"
}

public enum DroidLinkPorts {
    public static let protocolVersion: Int = 2
    public static let protocolMaxVersion: Int = 3
    public static let wsPort: UInt16 = 47921
    public static let filePort: UInt16 = 47922
    public static let discoveryUdpPort: UInt16 = 47923
    public static let virtualWebcamPort: UInt16 = 47924
    public static let mirrorStreamPort: UInt16 = 47925
    public static let chunkedTransferPort: UInt16 = 47926
    public static let extendedDisplayStreamPort: UInt16 = 47927
    public static let trackpadUdpPort: UInt16 = 47928
    public static let reverseAudioPort: UInt16 = 47929
    public static let macRemoteDesktopStreamPort: UInt16 = 47930
    public static let usbWsPort: UInt16 = 47931
    public static let usbFilePort: UInt16 = 47932
    public static let mdnsServiceType: String = "_droidlink._tcp"
}

public enum DroidLinkPlatform: String, Codable, CaseIterable, Sendable {
    case macos
    case android
    case ios
    case windows
    case linux
}

// MARK: - Capabilities & Platform Capability Transparency

public enum DroidLinkCapabilities {
    public static let files = "files"
    public static let resume = "resume"
    public static let folders = "folders"
    public static let thumbnails = "thumbnails"
    public static let clipboardE2EE = "clipboard_e2ee"
    public static let notifications = "notifications"
    public static let calls = "calls"
    public static let sms = "sms"
    public static let battery = "battery"
    public static let virtualWebcamV2 = "virtual_webcam_v2"
    public static let bleProximityChipkaoV2 = "ble_proximity_chipkao_v2"
    public static let parallelChunkedTransferV2 = "parallel_chunked_transfer_v2"
    public static let multiHostPairingV2 = "multi_host_pairing_v2"
    public static let wirelessTrackpadV2 = "wireless_trackpad_v2"
    public static let reverseAudioV2 = "reverse_audio_v2"
    public static let nativeVirtualMicV2 = "native_virtual_mic_v2"
    public static let bleProximityAutoLockV2 = "ble_proximity_autolock_v2"
    public static let appNotificationFilterV2 = "app_notification_filter_v2"
    public static let richNotificationActionsV2 = "rich_notification_actions_v2"
    public static let callHistoryDialerV2 = "call_history_dialer_v2"
    public static let dndBidirectionalV2 = "dnd_bidirectional_v2"
    public static let storageDashboardV2 = "storage_dashboard_v2"
    public static let clipboardPinnedFileV2 = "clipboard_pinned_file_v2"
    public static let findMyMacV2 = "find_my_mac_v2"
    public static let screenshotAutoPushV2 = "screenshot_autopush_v2"
    public static let quickNotesV2 = "quick_notes_v2"
    public static let scheduledBackupV2 = "scheduled_backup_v2"
    public static let iosCompanionV2 = "ios_companion_v2"
    public static let zeroAdbMirrorV3 = "zero_adb_mirror_v3"
    public static let encryptedWebcamV3 = "encrypted_webcam_v3"
    public static let continuityHandoffV3 = "continuity_handoff_v3"
    public static let macQuickActionsV3 = "mac_quick_actions_v3"
    public static let otpBridgeV3 = "otp_bridge_v3"
    public static let focusTimerV3 = "focus_timer_v3"

    // v3.1.0 Capabilities
    public static let vfsV3 = "vfs_v3"
    public static let deltaSyncV3 = "delta_sync_v3"
    public static let cameraRollLazyV3 = "camera_roll_lazy_v3"
    public static let quickShareOutboundV3 = "quick_share_outbound_v3"
    public static let apkInstallV3 = "apk_install_v3"
    public static let universalControlV3 = "universal_control_v3"
    public static let extendedDisplayV3 = "extended_display_v3"
    public static let bleInstantHotspotV3 = "ble_instant_hotspot_v3"
    public static let docScannerPdfV3 = "doc_scanner_pdf_v3"
    public static let biometricSudoSshV3 = "biometric_sudo_ssh_v3"
    public static let singleAppMirrorV3 = "single_app_mirror_v3"
    public static let onDeviceOcrV3 = "on_device_ocr_v3"
    public static let liveWebcamControlsV3 = "live_webcam_controls_v3"
    public static let voiceDictationV3 = "voice_dictation_v3"
    public static let smartOtpAutofillV3 = "smart_otp_autofill_v3"
    public static let browserTabHandoffV3 = "browser_tab_handoff_v3"
    public static let macroDeckV3 = "macro_deck_v3"
    public static let privacyBlackoutV3 = "privacy_blackout_v3"
    public static let callAudioAutomationV3 = "call_audio_automation_v3"
    public static let diagnosticsHealthV3 = "diagnostics_health_v3"
    public static let ecoPowerFsmV3 = "eco_power_fsm_v3"
    public static let offlineQueueV3 = "offline_queue_v3"
    public static let bleCompact15mV3 = "ble_compact_15m_v3"
    public static let macRemoteDesktopV3 = "mac_remote_desktop_v3"

    /// Full v3.1.0 capability list advertised by desktop hosts (macOS / Windows / Linux) and Android peers.
    public static let defaultFullV3: [String] = [
        files, resume, folders, thumbnails, clipboardE2EE,
        notifications, calls, sms, battery,
        virtualWebcamV2, bleProximityChipkaoV2,
        parallelChunkedTransferV2, multiHostPairingV2,
        wirelessTrackpadV2, reverseAudioV2,
        nativeVirtualMicV2, bleProximityAutoLockV2,
        appNotificationFilterV2, richNotificationActionsV2,
        callHistoryDialerV2, dndBidirectionalV2,
        storageDashboardV2, clipboardPinnedFileV2,
        findMyMacV2, screenshotAutoPushV2,
        quickNotesV2, scheduledBackupV2,
        iosCompanionV2, zeroAdbMirrorV3, encryptedWebcamV3,
        continuityHandoffV3, macQuickActionsV3, otpBridgeV3, focusTimerV3,
        vfsV3, deltaSyncV3, cameraRollLazyV3, quickShareOutboundV3,
        apkInstallV3, universalControlV3, extendedDisplayV3, bleInstantHotspotV3,
        docScannerPdfV3, biometricSudoSshV3, singleAppMirrorV3, onDeviceOcrV3,
        liveWebcamControlsV3, voiceDictationV3, smartOtpAutofillV3,
        browserTabHandoffV3, macroDeckV3, privacyBlackoutV3,
        callAudioAutomationV3, diagnosticsHealthV3, ecoPowerFsmV3,
        offlineQueueV3, bleCompact15mV3, macRemoteDesktopV3
    ]

    /// Backward-compatible alias advertising all v2 & v3.1.0 capabilities.
    public static let defaultFullV2: [String] = defaultFullV3

    /// Capabilities natively supported by iOS 16+ without private APIs or broken affordances.
    public static let defaultIOSV2: [String] = [
        files,
        resume,
        thumbnails,
        clipboardE2EE,
        battery,
        virtualWebcamV2,
        bleProximityChipkaoV2,
        parallelChunkedTransferV2,
        multiHostPairingV2,
        wirelessTrackpadV2,
        storageDashboardV2,
        clipboardPinnedFileV2,
        findMyMacV2,
        quickNotesV2,
        scheduledBackupV2,
        iosCompanionV2,
        reverseAudioV2,
        encryptedWebcamV3,
        continuityHandoffV3,
        macQuickActionsV3,
        focusTimerV3,
        vfsV3,
        deltaSyncV3,
        cameraRollLazyV3,
        universalControlV3,
        extendedDisplayV3,
        docScannerPdfV3,
        biometricSudoSshV3,
        onDeviceOcrV3,
        liveWebcamControlsV3,
        voiceDictationV3,
        browserTabHandoffV3,
        macroDeckV3,
        diagnosticsHealthV3,
        ecoPowerFsmV3,
        offlineQueueV3,
        bleCompact15mV3,
        macRemoteDesktopV3
    ]

    /// Capabilities advertised by Windows and Linux desktop host peers.
    public static let defaultDesktopCrossPlatformV3: [String] = defaultFullV3

    /// Android-only capabilities gracefully omitted from iOS negotiation because iOS restricts them at the OS sandbox level.
    public static let androidOnlyCapabilities: Set<String> = [
        notifications,
        appNotificationFilterV2,
        richNotificationActionsV2,
        sms,
        calls,
        callHistoryDialerV2,
        dndBidirectionalV2,
        apkInstallV3,
        singleAppMirrorV3,
        privacyBlackoutV3,
        quickShareOutboundV3
    ]
}

public struct UnsupportedPlatformFeature: Identifiable, Equatable, Sendable {
    public let id: String
    public let capability: String
    public let title: String
    public let reason: String

    public init(capability: String, title: String, reason: String) {
        self.id = capability
        self.capability = capability
        self.title = title
        self.reason = reason
    }
}

public struct PlatformCapabilityProfile: Equatable, Sendable {
    public let platform: DroidLinkPlatform
    public let supportedCapabilities: Set<String>
    public let unsupportedFeatures: [UnsupportedPlatformFeature]

    public init(
        platform: DroidLinkPlatform,
        supportedCapabilities: Set<String>,
        unsupportedFeatures: [UnsupportedPlatformFeature]
    ) {
        self.platform = platform
        self.supportedCapabilities = supportedCapabilities
        self.unsupportedFeatures = unsupportedFeatures
    }

    public func supports(_ capability: String) -> Bool {
        supportedCapabilities.contains(capability)
    }

    public static let iosDefault = PlatformCapabilityProfile(
        platform: .ios,
        supportedCapabilities: Set(DroidLinkCapabilities.defaultIOSV2),
        unsupportedFeatures: [
            UnsupportedPlatformFeature(
                capability: DroidLinkCapabilities.notifications,
                title: "Third-Party Notification Mirroring",
                reason: "iOS does not expose other apps' notifications to third-party companion apps."
            ),
            UnsupportedPlatformFeature(
                capability: DroidLinkCapabilities.dndBidirectionalV2,
                title: "System Focus / DND Override",
                reason: "iOS prevents third-party apps from toggling system-wide Do Not Disturb or Focus modes."
            ),
            UnsupportedPlatformFeature(
                capability: DroidLinkCapabilities.sms,
                title: "SMS & Call Log Sync",
                reason: "iOS restricts SMS database and Call History access for third-party applications."
            )
        ]
    )

    public static let macosDefault = PlatformCapabilityProfile(
        platform: .macos,
        supportedCapabilities: Set(DroidLinkCapabilities.defaultFullV3),
        unsupportedFeatures: []
    )

    public static let androidDefault = PlatformCapabilityProfile(
        platform: .android,
        supportedCapabilities: Set(DroidLinkCapabilities.defaultFullV3),
        unsupportedFeatures: []
    )

    public static let windowsDefault = PlatformCapabilityProfile(
        platform: .windows,
        supportedCapabilities: Set(DroidLinkCapabilities.defaultDesktopCrossPlatformV3),
        unsupportedFeatures: []
    )

    public static let linuxDefault = PlatformCapabilityProfile(
        platform: .linux,
        supportedCapabilities: Set(DroidLinkCapabilities.defaultDesktopCrossPlatformV3),
        unsupportedFeatures: []
    )

    public static func defaultProfile(for platform: DroidLinkPlatform) -> PlatformCapabilityProfile {
        switch platform {
        case .ios: return .iosDefault
        case .macos: return .macosDefault
        case .android: return .androidDefault
        case .windows: return .windowsDefault
        case .linux: return .linuxDefault
        }
    }
}

// MARK: - Protocol Negotiation

public struct SharedNegotiatedCapabilities: Equatable, Sendable {
    public let negotiatedVersion: Int
    public let activeCapabilities: Set<String>

    public var protocolVersion: Int { negotiatedVersion }

    public init(negotiatedVersion: Int, activeCapabilities: Set<String>) {
        self.negotiatedVersion = negotiatedVersion
        self.activeCapabilities = activeCapabilities
    }

    public func supports(_ capability: String) -> Bool {
        activeCapabilities.contains(capability)
    }

    public var isV2: Bool { negotiatedVersion >= 2 }
    public var isV3: Bool { negotiatedVersion >= 3 }
}

public enum SharedProtocolNegotiator {
    public static func negotiate(
        localVersion: Int = DroidLinkPorts.protocolVersion,
        peerVersion: Int?,
        localCapabilities: [String],
        peerCapabilities: [String]?
    ) -> SharedNegotiatedCapabilities {
        let effectivePeer = max(1, peerVersion ?? 1)
        let version = min(localVersion, effectivePeer)
        let shared = Set(localCapabilities).intersection(Set(peerCapabilities ?? []))
        let filtered: Set<String> = version < 2
            ? shared.filter { !$0.hasSuffix("_v2") && !$0.hasSuffix("_v3") }
            : shared
        return SharedNegotiatedCapabilities(negotiatedVersion: version, activeCapabilities: filtered)
    }

    /// Negotiates protocol version (supporting v2/v3 range negotiation while remaining 100% backward compatible
    /// with v1/v2 `AuthHelloPayload` peers) and returns the intersecting capability set.
    public static func negotiateHandshake(
        localHello: AuthHelloPayload,
        peerHello: AuthHelloPayload
    ) -> SharedNegotiatedCapabilities {
        let localMax = max(localHello.protocolVersion, localHello.maxProtocolVersion ?? localHello.protocolVersion)
        let peerMax = max(peerHello.protocolVersion, peerHello.maxProtocolVersion ?? peerHello.protocolVersion)
        return negotiate(
            localVersion: localMax,
            peerVersion: peerMax,
            localCapabilities: localHello.capabilities,
            peerCapabilities: peerHello.capabilities
        )
    }
}

// MARK: - Crypto & Validation Helpers

public enum DroidLinkCrypto {
    /// Deterministic 6-digit Short Authentication String (SAS) derived from both peers' X.509 SHA-256 fingerprints.
    public static func sasCode(fingerprintA: String, fingerprintB: String) -> String {
        let a = normalizeFingerprint(fingerprintA).uppercased()
        let b = normalizeFingerprint(fingerprintB).uppercased()
        let ordered = a < b ? "\(a):\(b)" : "\(b):\(a)"
        let digest = SHA256.hash(data: Data(ordered.utf8))
        let bytes = Array(digest)
        let b0: UInt32 = UInt32(bytes[0]) << 24
        let b1: UInt32 = UInt32(bytes[1]) << 16
        let b2: UInt32 = UInt32(bytes[2]) << 8
        let b3: UInt32 = UInt32(bytes[3])
        let rawNum: UInt32 = b0 | b1 | b2 | b3
        let num: UInt32 = rawNum % 1_000_000
        return String(format: "%06u", num)
    }

    /// Computes HMAC-SHA256 proof over `clientFp:serverFp` using a one-time QR token or 6-digit PIN.
    public static func qrPairingProof(token: String, clientFingerprint: String, serverFingerprint: String) -> String {
        let key = SymmetricKey(data: Data(token.utf8))
        let message = "\(normalizeFingerprint(clientFingerprint).uppercased()):\(normalizeFingerprint(serverFingerprint).uppercased())"
        let mac = HMAC<SHA256>.authenticationCode(for: Data(message.utf8), using: key)
        return mac.map { String(format: "%02X", $0) }.joined()
    }

    public static func sha256Hex(_ data: Data, uppercase: Bool = false) -> String {
        let fmt = uppercase ? "%02X" : "%02x"
        return SHA256.hash(data: data).map { String(format: fmt, $0) }.joined()
    }

    public static func normalizeFingerprint(_ fp: String) -> String {
        fp.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ":", with: "")
            .replacingOccurrences(of: " ", with: "")
            .lowercased()
    }

    public static func constantTimeEqual(_ a: Data, _ b: Data) -> Bool {
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for (x, y) in zip(a, b) { diff |= (x ^ y) }
        return diff == 0
    }
}

public enum DroidLinkValidation {
    public static func isValidSHA256Hex(_ value: String) -> Bool {
        let cleaned = DroidLinkCrypto.normalizeFingerprint(value)
        guard cleaned.count == 64 else { return false }
        return cleaned.unicodeScalars.allSatisfy {
            ($0 >= "0" && $0 <= "9") || ($0 >= "a" && $0 <= "f")
        }
    }

    public static func isValidPort(_ port: Int) -> Bool {
        port >= 1024 && port <= 65535
    }

    public static func isSafeIdentifier(_ value: String) -> Bool {
        guard !value.isEmpty, value.count <= 128 else { return false }
        return value.unicodeScalars.allSatisfy {
            ($0 >= "a" && $0 <= "z") ||
            ($0 >= "A" && $0 <= "Z") ||
            ($0 >= "0" && $0 <= "9") ||
            $0 == "-" || $0 == "_" || $0 == "."
        }
    }

    public static func isValidIPv4(_ ip: String) -> Bool {
        let parts = ip.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        return parts.allSatisfy { part in
            guard let n = Int(part), n >= 0 && n <= 255 else { return false }
            return String(n) == part
        }
    }

    public static func sanitizeFileName(_ raw: String) -> String {
        let base = (raw as NSString).lastPathComponent
        let cleaned = base.replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "\\", with: "_")
            .replacingOccurrences(of: "\0", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.isEmpty || cleaned == "." || cleaned == ".." {
            return "file_\(Int(Date().timeIntervalSince1970))"
        }
        return String(cleaned.prefix(200))
    }
}

// MARK: - Message Types

public enum MessageType: String, Codable, CaseIterable, Sendable {
    // Pairing & Session
    case pairRequest = "pair_request"
    case pairResponse = "pair_response"
    case pairConfirm = "pair_confirm"
    case pairRevoke = "pair_revoke"
    case authHello = "auth_hello"
    case authAck = "auth_ack"
    case ping = "ping"
    case pong = "pong"
    case deviceInfo = "device_info"

    // Notifications
    case notificationPost = "notification_post"
    case notificationUpdate = "notification_update"
    case notificationDismiss = "notification_dismiss"
    case notificationReply = "notification_reply"
    case notificationAction = "notification_action"
    case notificationSyncRequest = "notification_sync_request"

    // SMS / MMS
    case smsThreadsRequest = "sms_threads_request"
    case smsThreadsResponse = "sms_threads_response"
    case smsMessagesRequest = "sms_messages_request"
    case smsMessagesResponse = "sms_messages_response"
    case smsSend = "sms_send"
    case smsSendResult = "sms_send_result"
    case smsReceived = "sms_received"

    // Calls
    case callState = "call_state"
    case callDial = "call_dial"
    case callAnswer = "call_answer"
    case callDecline = "call_decline"
    case callEnd = "call_end"
    case callMute = "call_mute"
    case callMissedAlert = "call_missed_alert"

    // Media Control
    case mediaState = "media_state"
    case mediaCommand = "media_command"

    // Presentation Remote
    case presentationCommand = "presentation_command"
    case presentationState = "presentation_state"

    // Find My Phone
    case findPhoneRing = "find_phone_ring"
    case findPhoneStop = "find_phone_stop"
    case findPhoneAck = "find_phone_ack"

    // Clipboard
    case clipboardPush = "clipboard_push"
    case clipboardSyncRequest = "clipboard_sync_request"
    case clipboardHistoryResponse = "clipboard_history_response"

    // File & Folder Sync
    case fileOffer = "file_offer"
    case fileAccept = "file_accept"
    case fileReject = "file_reject"
    case fileProgress = "file_progress"
    case fileComplete = "file_complete"
    case folderSyncManifest = "folder_sync_manifest"
    case folderSyncDiff = "folder_sync_diff"

    // Auto Photo Backup
    case photoBackupStatus = "photo_backup_status"
    case photoBackupRequest = "photo_backup_request"
    case photoBackupOffer = "photo_backup_offer"
    case photoBackupAck = "photo_backup_ack"

    // Link Open
    case openLink = "open_link"

    // Battery & DND
    case batteryStatus = "battery_status"
    case dndState = "dnd_state"
    case dndSet = "dnd_set"

    // Webcam & Mic Signaling
    case avStreamStart = "av_stream_start"
    case avStreamStop = "av_stream_stop"
    case avStreamOffer = "av_stream_offer"
    case avStreamAnswer = "av_stream_answer"
    case avStreamIce = "av_stream_ice"
    case avStreamConfig = "av_stream_config"
    case avStreamTelemetry = "av_stream_telemetry"

    // BLE Proximity Chipkao-Transfer
    case proximityHandoffIntent = "proximity_handoff_intent"
    case proximityHandoffConfirm = "proximity_handoff_confirm"
    case proximityHandoffReject = "proximity_handoff_reject"
    case proximityHandoffCancel = "proximity_handoff_cancel"

    // Parallel Multi-Stream Chunked Transfer
    case chunkedTransferOffer = "chunked_transfer_offer"
    case chunkedTransferAccept = "chunked_transfer_accept"
    case chunkedTransferResumeQuery = "chunked_transfer_resume_query"
    case chunkedTransferResumeBitmap = "chunked_transfer_resume_bitmap"
    case chunkedTransferChunkAck = "chunked_transfer_chunk_ack"
    case chunkedTransferPause = "chunked_transfer_pause"
    case chunkedTransferResume = "chunked_transfer_resume"
    case chunkedTransferComplete = "chunked_transfer_complete"

    // Multi-Host Pairing
    case hostProfileSync = "host_profile_sync"
    case hostProfileUpdate = "host_profile_update"

    // Phase 2 (#6): Wireless Trackpad & Keyboard
    case trackpadStart = "trackpad_start"
    case trackpadStop = "trackpad_stop"
    case trackpadStatus = "trackpad_status"
    case trackpadPacket = "trackpad_packet"

    // Phase 2 (#9): Reverse Audio Streaming (Mac -> Phone)
    case reverseAudioStart = "reverse_audio_start"
    case reverseAudioStop = "reverse_audio_stop"
    case reverseAudioConfig = "reverse_audio_config"
    case reverseAudioTelemetry = "reverse_audio_telemetry"

    // Phase 2 (#10): Native Virtual Mic Status
    case virtualMicStatus = "virtual_mic_status"

    // Phase 2 (#15): BLE Proximity Auto-Lock & Biometric-Gated Auto-Unlock
    case proximityLockConfig = "proximity_lock_config"
    case proximityLockStatus = "proximity_lock_status"
    case proximityUnlockChallenge = "proximity_unlock_challenge"
    case proximityUnlockResponse = "proximity_unlock_response"

    // Phase 3 (#4 & #14): Per-App Notification Filter & Rich Notification Actions
    case installedAppsRequest = "installed_apps_request"
    case installedAppsResponse = "installed_apps_response"
    case notificationFilterSync = "notification_filter_sync"

    // Phase 3 (#5): Mac Dialer & Synced Call History
    case callHistoryRequest = "call_history_request"
    case callHistoryResponse = "call_history_response"
    case callDialResult = "call_dial_result"

    // Phase 3 (#8): Bidirectional DND / Focus Mode Sync
    case dndSyncConfig = "dnd_sync_config"

    // Phase 3 (#11): Low-Battery Alert & Storage Dashboard
    case storageStatusRequest = "storage_status_request"
    case storageStatusResponse = "storage_status_response"
    case lowBatteryAlert = "low_battery_alert"

    // Phase 3 (#12): Pinned Clipboard Snippets & Cross-Device File Copy-Paste
    case clipboardPinnedSync = "clipboard_pinned_sync"
    case clipboardFileHandle = "clipboard_file_handle"
    case clipboardFilePull = "clipboard_file_pull"

    // Phase 3 (#13): Find My Mac
    case findMacRing = "find_mac_ring"
    case findMacStop = "find_mac_stop"
    case findMacAck = "find_mac_ack"

    // Phase 3 (#16): Screenshot Auto-Push
    case screenshotPush = "screenshot_push"
    case screenshotConfig = "screenshot_config"

    // Phase 3 (#18): Shared Quick Notes
    case notesSyncRequest = "notes_sync_request"
    case notesSyncResponse = "notes_sync_response"
    case noteUpsert = "note_upsert"
    case noteDelete = "note_delete"

    // Phase 3 (#19): Scheduled Auto-Backup
    case scheduledBackupConfig = "scheduled_backup_config"
    case scheduledBackupManifestSync = "scheduled_backup_manifest_sync"

    // v3.0.0: Zero-ADB Hardware Screen Mirroring & Accessibility Remote Control
    case mirrorStart = "mirror_start"
    case mirrorStop = "mirror_stop"
    case mirrorConfig = "mirror_config"
    case mirrorStatus = "mirror_status"
    case mirrorInput = "mirror_input"
    case mirrorFileDrop = "mirror_file_drop"

    // v3.0.0 Phase 2: 4-Mode Zero-Developer-Options Multi-Network & P2P ICE Signaling
    case networkEndpoints = "network_endpoints"
    case p2pIceSignal = "p2p_ice_signal"

    // v3.0.0 Phase 4: Cross-Device Handoff, Mac Quick Actions, Smart 2FA OTP Bridge & Shared Focus Timer
    case handoffActivity = "handoff_activity"
    case handoffResume = "handoff_resume"
    case macActionExec = "mac_action_exec"
    case macActionResult = "mac_action_result"
    case otpCodeBridge = "otp_code_bridge"
    case focusTimerSync = "focus_timer_sync"

    // v3.1.0: Virtual File System (VFS)
    case fsList = "fs_list"
    case fsListResponse = "fs_list_response"
    case fsStat = "fs_stat"
    case fsStatResponse = "fs_stat_response"
    case fsThumbnail = "fs_thumbnail"
    case fsThumbnailResponse = "fs_thumbnail_response"
    case fsMkdir = "fs_mkdir"
    case fsRename = "fs_rename"
    case fsDelete = "fs_delete"
    case fsOpResult = "fs_op_result"
    case fsRangePull = "fs_range_pull"
    case fsRangePullResponse = "fs_range_pull_response"
    case fsRangePush = "fs_range_push"
    case fsRangePushAck = "fs_range_push_ack"

    // v3.1.0: Delta Sync
    case deltaSig = "delta_sig"
    case deltaPatch = "delta_patch"
    case deltaPatchAck = "delta_patch_ack"
    case deltaConflict = "delta_conflict"

    // v3.1.0: Camera Roll Lazy Preview
    case cameraRollList = "camera_roll_list"
    case cameraRollListResponse = "camera_roll_list_response"
    case cameraRollThumb = "camera_roll_thumb"
    case cameraRollThumbResponse = "camera_roll_thumb_response"
    case cameraRollFetch = "camera_roll_fetch"
    case cameraRollFetchResponse = "camera_roll_fetch_response"

    // v3.1.0: Outbound Quick Share & APK Install
    case quickShareSend = "quick_share_send"
    case quickShareStatus = "quick_share_status"
    case apkInstallRequest = "apk_install_request"
    case apkInstallStatus = "apk_install_status"

    // v3.1.0: Universal Control & Extended Display
    case ucEdgeEnter = "uc_edge_enter"
    case ucInput = "uc_input"
    case ucEdgeExit = "uc_edge_exit"
    case ucState = "uc_state"
    case extDisplayConfig = "ext_display_config"
    case extDisplayStatus = "ext_display_status"
    case extDisplayTouch = "ext_display_touch"

    // v3.1.0: BLE Instant Hotspot, Document Scanner & PDF Markup
    case hotspotRequest = "hotspot_request"
    case hotspotStatus = "hotspot_status"
    case docScanRequest = "doc_scan_request"
    case docScanResult = "doc_scan_result"
    case pdfMarkupSync = "pdf_markup_sync"

    // v3.1.0: Biometric sudo/SSH Challenge-Response & Single-App Mirror
    case bioAuthChallenge = "bio_auth_challenge"
    case bioAuthResponse = "bio_auth_response"
    case singleAppMirrorLaunch = "single_app_mirror_launch"
    case singleAppMirrorStatus = "single_app_mirror_status"

    // v3.1.0: On-Device OCR, Live Webcam Controls & Voice Dictation
    case ocrRequest = "ocr_request"
    case ocrResult = "ocr_result"
    case webcamControlUpdate = "webcam_control_update"
    case webcamControlState = "webcam_control_state"
    case voiceDictationStart = "voice_dictation_start"
    case voiceDictationChunk = "voice_dictation_chunk"
    case voiceDictationStop = "voice_dictation_stop"

    // v3.1.0: Smart OTP Auto-Fill, Browser Tab Handoff, Macro Deck & Privacy Blackout
    case otpAutofillRequest = "otp_autofill_request"
    case otpAutofillResult = "otp_autofill_result"
    case browserTabHandoff = "browser_tab_handoff"
    case browserTabAck = "browser_tab_ack"
    case macroDeckState = "macro_deck_state"
    case macroDeckTrigger = "macro_deck_trigger"
    case macroDeckResult = "macro_deck_result"
    case privacyBlackoutSet = "privacy_blackout_set"
    case privacyBlackoutStatus = "privacy_blackout_status"

    // v3.1.0: Call Audio, Automation Triggers, Diagnostics & Eco Power Sync
    case callAudioRoute = "call_audio_route"
    case automationTrigger = "automation_trigger"
    case automationResult = "automation_result"
    case diagnosticsRequest = "diagnostics_request"
    case diagnosticsReport = "diagnostics_report"
    case ecoPowerConfig = "eco_power_config"
    case ecoPowerStatus = "eco_power_status"

    // v3.1.0: Mac Remote Desktop & Headless Mac mini Mode
    case macRemoteDesktopConfig = "mac_remote_desktop_config"
    case macRemoteDesktopStatus = "mac_remote_desktop_status"
    case macRemoteDesktopInput = "mac_remote_desktop_input"

    // Error
    case error = "error"
}

// MARK: - Dynamic JSON Value for Type-Erased Routing

public enum JSONValue: Codable, Equatable, Sendable {
    case string(String)
    case int(Int64)
    case double(Double)
    case bool(Bool)
    case array([JSONValue])
    case object([String: JSONValue])
    case null

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let boolVal = try? container.decode(Bool.self) {
            self = .bool(boolVal)
        } else if let intVal = try? container.decode(Int64.self) {
            self = .int(intVal)
        } else if let doubleVal = try? container.decode(Double.self) {
            self = .double(doubleVal)
        } else if let stringVal = try? container.decode(String.self) {
            self = .string(stringVal)
        } else if let arrayVal = try? container.decode([JSONValue].self) {
            self = .array(arrayVal)
        } else if let objectVal = try? container.decode([String: JSONValue].self) {
            self = .object(objectVal)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let v): try container.encode(v)
        case .int(let v): try container.encode(v)
        case .double(let v): try container.encode(v)
        case .bool(let v): try container.encode(v)
        case .array(let v): try container.encode(v)
        case .object(let v): try container.encode(v)
        case .null: try container.encodeNil()
        }
    }
}

// MARK: - Envelopes & Codec

public struct WireEnvelope<Payload: Codable & Sendable>: Codable, Sendable {
    public let v: Int
    public let id: String
    public let ts: Int64
    public let deviceId: String
    public let targetDeviceId: String?
    public let type: MessageType
    public let payload: Payload

    public init(
        v: Int = DroidLinkPorts.protocolVersion,
        id: String = UUID().uuidString,
        ts: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
        deviceId: String,
        targetDeviceId: String? = nil,
        type: MessageType,
        payload: Payload
    ) {
        self.v = v
        self.id = id
        self.ts = ts
        self.deviceId = deviceId
        self.targetDeviceId = targetDeviceId
        self.type = type
        self.payload = payload
    }
}

public struct RawWireEnvelope: Codable, Sendable {
    public let v: Int
    public let id: String
    public let ts: Int64
    public let deviceId: String
    public let targetDeviceId: String?
    public let type: MessageType
    public let payload: [String: JSONValue]

    public init(
        v: Int = DroidLinkPorts.protocolVersion,
        id: String = UUID().uuidString,
        ts: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
        deviceId: String,
        targetDeviceId: String? = nil,
        type: MessageType,
        payload: [String: JSONValue]
    ) {
        self.v = v
        self.id = id
        self.ts = ts
        self.deviceId = deviceId
        self.targetDeviceId = targetDeviceId
        self.type = type
        self.payload = payload
    }

    public func decodePayload<T: Decodable>(_ type: T.Type) throws -> T {
        let data = try ProtocolCodec.encoder.encode(payload)
        return try ProtocolCodec.decoder.decode(T.self, from: data)
    }
}

public enum ProtocolCodec {
    public static let encoder: JSONEncoder = {
        let enc = JSONEncoder()
        enc.outputFormatting = [.withoutEscapingSlashes]
        return enc
    }()

    public static let decoder: JSONDecoder = {
        JSONDecoder()
    }()

    public static func encode<P: Codable & Sendable>(
        type: MessageType,
        deviceId: String,
        targetDeviceId: String? = nil,
        payload: P
    ) throws -> Data {
        let envelope = WireEnvelope(
            deviceId: deviceId,
            targetDeviceId: targetDeviceId,
            type: type,
            payload: payload
        )
        return try encoder.encode(envelope)
    }

    public static func decodeRaw(from data: Data) throws -> RawWireEnvelope {
        try decoder.decode(RawWireEnvelope.self, from: data)
    }

    public static func decodePayload<T: Decodable>(_ payload: [String: JSONValue], as type: T.Type) throws -> T {
        let data = try encoder.encode(payload)
        return try decoder.decode(T.self, from: data)
    }
}

// MARK: - Pairing QR Code Formats (`dl2://` and `droidlink://pair?...`)

public struct CompactQRPayload: Codable, Equatable, Sendable {
    public let v: Int
    public let id: String
    public let n: String
    public let h: [String]
    public let p: Int
    public let fp: String
    public let t: String

    public init(
        v: Int = DroidLinkPorts.protocolVersion,
        id: String,
        n: String,
        h: [String],
        p: Int = Int(DroidLinkPorts.wsPort),
        fp: String,
        t: String
    ) {
        self.v = v
        self.id = id
        self.n = n
        self.h = h
        self.p = p
        self.fp = fp
        self.t = t
    }

    public func encodeURI() throws -> String {
        let data = try ProtocolCodec.encoder.encode(self)
        let base64 = data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return "dl2://\(base64)"
    }

    public static func decodeURI(_ uri: String) throws -> CompactQRPayload {
        guard uri.hasPrefix("dl2://") else {
            throw NSError(domain: "DroidLink.QR", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid QR scheme"])
        }
        var b64 = String(uri.dropFirst("dl2://".count))
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let rem = b64.count % 4
        if rem > 0 {
            b64.append(String(repeating: "=", count: 4 - rem))
        }
        guard let data = Data(base64Encoded: b64) else {
            throw NSError(domain: "DroidLink.QR", code: 2, userInfo: [NSLocalizedDescriptionKey: "Invalid Base64URL"])
        }
        return try ProtocolCodec.decoder.decode(CompactQRPayload.self, from: data)
    }
}

/// Unified parsed pairing invitation accepting both `dl2://<base64url>` and `droidlink://pair?d=...&n=...&i=...&p=...&x=...&f=...&t=...`.
public struct DroidLinkPairingInvitation: Equatable, Sendable {
    public let macDeviceId: String
    public let macName: String
    public let candidateHosts: [String]
    public let wsPort: UInt16
    public let filePort: UInt16
    public let certFingerprint: String
    public let pairingToken: String
    public let protocolVersion: Int

    public init(
        macDeviceId: String,
        macName: String,
        candidateHosts: [String],
        wsPort: UInt16 = DroidLinkPorts.wsPort,
        filePort: UInt16 = DroidLinkPorts.filePort,
        certFingerprint: String,
        pairingToken: String,
        protocolVersion: Int = DroidLinkPorts.protocolVersion
    ) {
        self.macDeviceId = macDeviceId
        self.macName = macName
        self.candidateHosts = candidateHosts
        self.wsPort = wsPort
        self.filePort = filePort
        self.certFingerprint = DroidLinkCrypto.normalizeFingerprint(certFingerprint)
        self.pairingToken = pairingToken
        self.protocolVersion = protocolVersion
    }

    public static func parse(uri: String) throws -> DroidLinkPairingInvitation {
        let trimmed = uri.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("dl2://") {
            let compact = try CompactQRPayload.decodeURI(trimmed)
            guard DroidLinkValidation.isValidSHA256Hex(compact.fp),
                  DroidLinkValidation.isValidPort(compact.p),
                  !compact.h.isEmpty,
                  !compact.t.isEmpty else {
                throw NSError(domain: "DroidLink.QR", code: 3, userInfo: [NSLocalizedDescriptionKey: "Incomplete dl2:// QR payload"])
            }
            return DroidLinkPairingInvitation(
                macDeviceId: compact.id,
                macName: compact.n,
                candidateHosts: compact.h,
                wsPort: UInt16(compact.p),
                filePort: DroidLinkPorts.filePort,
                certFingerprint: compact.fp,
                pairingToken: compact.t,
                protocolVersion: compact.v
            )
        }

        if trimmed.hasPrefix("droidlink://pair") {
            guard let components = URLComponents(string: trimmed),
                  let items = components.queryItems else {
                throw NSError(domain: "DroidLink.QR", code: 4, userInfo: [NSLocalizedDescriptionKey: "Malformed droidlink://pair URI"])
            }
            func q(_ name: String) -> String? {
                items.first(where: { $0.name == name })?.value
            }
            guard let deviceId = q("d"),
                  let name = q("n"),
                  let ip = q("i"),
                  let fp = q("f"),
                  let token = q("t"),
                  DroidLinkValidation.isValidSHA256Hex(fp) else {
                throw NSError(domain: "DroidLink.QR", code: 5, userInfo: [NSLocalizedDescriptionKey: "Missing required query parameters in droidlink://pair URI"])
            }
            let wsPortInt = Int(q("p") ?? "") ?? Int(DroidLinkPorts.wsPort)
            let filePortInt = Int(q("x") ?? "") ?? Int(DroidLinkPorts.filePort)
            let hosts = ip.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            guard !hosts.isEmpty,
                  DroidLinkValidation.isValidPort(wsPortInt),
                  DroidLinkValidation.isValidPort(filePortInt) else {
                throw NSError(domain: "DroidLink.QR", code: 6, userInfo: [NSLocalizedDescriptionKey: "Invalid host or port in QR URI"])
            }
            return DroidLinkPairingInvitation(
                macDeviceId: deviceId,
                macName: name,
                candidateHosts: hosts,
                wsPort: UInt16(wsPortInt),
                filePort: UInt16(filePortInt),
                certFingerprint: fp,
                pairingToken: token,
                protocolVersion: DroidLinkPorts.protocolVersion
            )
        }

        throw NSError(domain: "DroidLink.QR", code: 7, userInfo: [NSLocalizedDescriptionKey: "Unrecognized DroidLink QR code format"])
    }
}

// MARK: - Pairing & Session Payloads

public struct PairRequestPayload: Codable, Sendable {
    public let deviceId: String
    public let deviceName: String
    public let deviceModel: String
    public let platform: String
    public let osVersion: String
    public let appVersion: String
    public let certFingerprint: String
    public let certPem: String
    public let pairingToken: String
    public let wsPort: Int
    public let filePort: Int
    public let replaceExisting: Bool

    public init(
        deviceId: String,
        deviceName: String,
        deviceModel: String,
        platform: String,
        osVersion: String,
        appVersion: String,
        certFingerprint: String,
        certPem: String,
        pairingToken: String,
        wsPort: Int = Int(DroidLinkPorts.wsPort),
        filePort: Int = Int(DroidLinkPorts.filePort),
        replaceExisting: Bool = true
    ) {
        self.deviceId = deviceId
        self.deviceName = deviceName
        self.deviceModel = deviceModel
        self.platform = platform
        self.osVersion = osVersion
        self.appVersion = appVersion
        self.certFingerprint = certFingerprint
        self.certPem = certPem
        self.pairingToken = pairingToken
        self.wsPort = wsPort
        self.filePort = filePort
        self.replaceExisting = replaceExisting
    }
}

public struct PairResponsePayload: Codable, Sendable {
    public let accepted: Bool
    public let deviceId: String
    public let deviceName: String
    public let deviceModel: String
    public let platform: String
    public let certFingerprint: String
    public let certPem: String
    public let wsPort: Int
    public let filePort: Int
    public let reason: String?

    public init(
        accepted: Bool,
        deviceId: String,
        deviceName: String,
        deviceModel: String,
        platform: String,
        certFingerprint: String,
        certPem: String,
        wsPort: Int = Int(DroidLinkPorts.wsPort),
        filePort: Int = Int(DroidLinkPorts.filePort),
        reason: String? = nil
    ) {
        self.accepted = accepted
        self.deviceId = deviceId
        self.deviceName = deviceName
        self.deviceModel = deviceModel
        self.platform = platform
        self.certFingerprint = certFingerprint
        self.certPem = certPem
        self.wsPort = wsPort
        self.filePort = filePort
        self.reason = reason
    }
}

public struct PairConfirmPayload: Codable, Sendable {
    public let deviceId: String
    public let paired: Bool
    public let certFingerprint: String

    public init(deviceId: String, paired: Bool, certFingerprint: String) {
        self.deviceId = deviceId
        self.paired = paired
        self.certFingerprint = certFingerprint
    }
}

public struct AuthHelloPayload: Codable, Equatable, Sendable {
    public let protocolVersion: Int
    public let minProtocolVersion: Int?
    public let maxProtocolVersion: Int?
    public let deviceId: String
    public let deviceName: String
    public let deviceModel: String
    public let platform: String
    public let osVersion: String
    public let appVersion: String
    public let certFingerprint: String
    public let ecoPowerProfile: String?
    public let capabilities: [String]

    public var resolvedPlatform: DroidLinkPlatform? {
        DroidLinkPlatform(rawValue: platform.lowercased())
    }

    public init(
        protocolVersion: Int = DroidLinkPorts.protocolVersion,
        minProtocolVersion: Int? = nil,
        maxProtocolVersion: Int? = nil,
        deviceId: String,
        deviceName: String,
        deviceModel: String,
        platform: String,
        osVersion: String,
        appVersion: String,
        certFingerprint: String,
        ecoPowerProfile: String? = nil,
        capabilities: [String]
    ) {
        self.protocolVersion = protocolVersion
        self.minProtocolVersion = minProtocolVersion
        self.maxProtocolVersion = maxProtocolVersion
        self.deviceId = deviceId
        self.deviceName = deviceName
        self.deviceModel = deviceModel
        self.platform = platform
        self.osVersion = osVersion
        self.appVersion = appVersion
        self.certFingerprint = certFingerprint
        self.ecoPowerProfile = ecoPowerProfile
        self.capabilities = capabilities
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.protocolVersion = try c.decodeIfPresent(Int.self, forKey: .protocolVersion) ?? 1
        self.minProtocolVersion = try c.decodeIfPresent(Int.self, forKey: .minProtocolVersion)
        self.maxProtocolVersion = try c.decodeIfPresent(Int.self, forKey: .maxProtocolVersion)
        self.deviceId = try c.decode(String.self, forKey: .deviceId)
        self.deviceName = try c.decode(String.self, forKey: .deviceName)
        self.deviceModel = try c.decode(String.self, forKey: .deviceModel)
        self.platform = try c.decode(String.self, forKey: .platform)
        self.osVersion = try c.decode(String.self, forKey: .osVersion)
        self.appVersion = try c.decode(String.self, forKey: .appVersion)
        self.certFingerprint = try c.decode(String.self, forKey: .certFingerprint)
        self.ecoPowerProfile = try c.decodeIfPresent(String.self, forKey: .ecoPowerProfile)
        self.capabilities = try c.decodeIfPresent([String].self, forKey: .capabilities) ?? []
    }
}

public struct AuthAckPayload: Codable, Equatable, Sendable {
    public let protocolVersion: Int
    public let minProtocolVersion: Int?
    public let maxProtocolVersion: Int?
    public let authenticated: Bool
    public let deviceId: String
    public let deviceName: String
    public let platform: String?
    public let ecoPowerProfile: String?
    public let reason: String?
    public let requiresRepair: Bool
    public let negotiatedCapabilities: [String]

    public var resolvedPlatform: DroidLinkPlatform? {
        platform.flatMap { DroidLinkPlatform(rawValue: $0.lowercased()) }
    }

    public init(
        protocolVersion: Int = DroidLinkPorts.protocolVersion,
        minProtocolVersion: Int? = nil,
        maxProtocolVersion: Int? = nil,
        authenticated: Bool,
        deviceId: String,
        deviceName: String,
        platform: String? = nil,
        ecoPowerProfile: String? = nil,
        reason: String? = nil,
        requiresRepair: Bool = false,
        negotiatedCapabilities: [String] = []
    ) {
        self.protocolVersion = protocolVersion
        self.minProtocolVersion = minProtocolVersion
        self.maxProtocolVersion = maxProtocolVersion
        self.authenticated = authenticated
        self.deviceId = deviceId
        self.deviceName = deviceName
        self.platform = platform
        self.ecoPowerProfile = ecoPowerProfile
        self.reason = reason
        self.requiresRepair = requiresRepair
        self.negotiatedCapabilities = negotiatedCapabilities
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.protocolVersion = try c.decodeIfPresent(Int.self, forKey: .protocolVersion) ?? 1
        self.minProtocolVersion = try c.decodeIfPresent(Int.self, forKey: .minProtocolVersion)
        self.maxProtocolVersion = try c.decodeIfPresent(Int.self, forKey: .maxProtocolVersion)
        self.authenticated = try c.decode(Bool.self, forKey: .authenticated)
        self.deviceId = try c.decode(String.self, forKey: .deviceId)
        self.deviceName = try c.decode(String.self, forKey: .deviceName)
        self.platform = try c.decodeIfPresent(String.self, forKey: .platform)
        self.ecoPowerProfile = try c.decodeIfPresent(String.self, forKey: .ecoPowerProfile)
        self.reason = try c.decodeIfPresent(String.self, forKey: .reason)
        self.requiresRepair = try c.decodeIfPresent(Bool.self, forKey: .requiresRepair) ?? false
        self.negotiatedCapabilities = try c.decodeIfPresent([String].self, forKey: .negotiatedCapabilities) ?? []
    }
}

public struct PingPayload: Codable, Sendable {
    public let seq: Int
    public init(seq: Int) { self.seq = seq }
}

public struct PongPayload: Codable, Sendable {
    public let seq: Int
    public let echoTs: Int64
    public init(seq: Int, echoTs: Int64) { self.seq = seq; self.echoTs = echoTs }
}

public struct DeviceInfoPayload: Codable, Sendable {
    public let deviceId: String
    public let deviceName: String
    public let deviceModel: String
    public let platform: String
    public let osVersion: String
    public let ipAddresses: [String]
    public let wsPort: Int
    public let filePort: Int
    public let transportMode: String

    public init(
        deviceId: String,
        deviceName: String,
        deviceModel: String,
        platform: String,
        osVersion: String,
        ipAddresses: [String],
        wsPort: Int = Int(DroidLinkPorts.wsPort),
        filePort: Int = Int(DroidLinkPorts.filePort),
        transportMode: String = "wifi"
    ) {
        self.deviceId = deviceId
        self.deviceName = deviceName
        self.deviceModel = deviceModel
        self.platform = platform
        self.osVersion = osVersion
        self.ipAddresses = ipAddresses
        self.wsPort = wsPort
        self.filePort = filePort
        self.transportMode = transportMode
    }
}

// MARK: - Notification Payloads

public struct NotificationActionItem: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let title: String
    public let isReply: Bool
    public let semanticAction: String?

    public init(id: String, title: String, isReply: Bool, semanticAction: String? = nil) {
        self.id = id
        self.title = title
        self.isReply = isReply
        self.semanticAction = semanticAction
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.title = try c.decode(String.self, forKey: .title)
        self.isReply = try c.decode(Bool.self, forKey: .isReply)
        self.semanticAction = try c.decodeIfPresent(String.self, forKey: .semanticAction)
    }
}

public struct NotificationPostPayload: Codable, Equatable, Identifiable, Sendable {
    public var id: String { key }
    public let key: String
    public let packageName: String
    public let appName: String
    public let title: String
    public let text: String
    public let subText: String?
    public let bigText: String?
    public let timestamp: Int64
    public let canReply: Bool
    public let replyActionLabel: String?
    public let isOngoing: Bool
    public let category: String?
    public let groupKey: String?
    public let appIconBase64: String?
    public let actions: [NotificationActionItem]

    public init(
        key: String,
        packageName: String,
        appName: String,
        title: String,
        text: String,
        subText: String? = nil,
        bigText: String? = nil,
        timestamp: Int64,
        canReply: Bool = false,
        replyActionLabel: String? = nil,
        isOngoing: Bool = false,
        category: String? = nil,
        groupKey: String? = nil,
        appIconBase64: String? = nil,
        actions: [NotificationActionItem] = []
    ) {
        self.key = key
        self.packageName = packageName
        self.appName = appName
        self.title = title
        self.text = text
        self.subText = subText
        self.bigText = bigText
        self.timestamp = timestamp
        self.canReply = canReply
        self.replyActionLabel = replyActionLabel
        self.isOngoing = isOngoing
        self.category = category
        self.groupKey = groupKey
        self.appIconBase64 = appIconBase64
        self.actions = actions
    }
}

public struct NotificationDismissPayload: Codable, Sendable {
    public let key: String
    public let packageName: String?

    public init(key: String, packageName: String? = nil) {
        self.key = key
        self.packageName = packageName
    }
}

public struct NotificationReplyPayload: Codable, Sendable {
    public let key: String
    public let actionId: String?
    public let replyText: String

    public init(key: String, actionId: String? = nil, replyText: String) {
        self.key = key
        self.actionId = actionId
        self.replyText = replyText
    }
}

public struct NotificationActionPayload: Codable, Sendable {
    public let key: String
    public let actionId: String

    public init(key: String, actionId: String) {
        self.key = key
        self.actionId = actionId
    }
}

public struct NotificationSyncRequestPayload: Codable, Sendable {
    public let includeIcons: Bool
    public init(includeIcons: Bool = true) { self.includeIcons = includeIcons }
}

// MARK: - SMS / MMS Payloads

public struct SmsThreadsRequestPayload: Codable, Sendable {
    public let limit: Int
    public let offset: Int

    public init(limit: Int = 40, offset: Int = 0) {
        self.limit = limit
        self.offset = offset
    }
}

public struct SmsThreadItem: Codable, Equatable, Identifiable, Sendable {
    public var id: String { threadId }
    public let threadId: String
    public let addresses: [String]
    public let contactName: String?
    public let snippet: String
    public let timestamp: Int64
    public let unreadCount: Int
    public let isMms: Bool

    public init(
        threadId: String,
        addresses: [String],
        contactName: String? = nil,
        snippet: String,
        timestamp: Int64,
        unreadCount: Int,
        isMms: Bool
    ) {
        self.threadId = threadId
        self.addresses = addresses
        self.contactName = contactName
        self.snippet = snippet
        self.timestamp = timestamp
        self.unreadCount = unreadCount
        self.isMms = isMms
    }
}

public struct SmsThreadsResponsePayload: Codable, Sendable {
    public let threads: [SmsThreadItem]

    public init(threads: [SmsThreadItem]) {
        self.threads = threads
    }
}

public struct SmsMessagesRequestPayload: Codable, Sendable {
    public let threadId: String
    public let limit: Int
    public let beforeTimestamp: Int64?

    public init(threadId: String, limit: Int = 80, beforeTimestamp: Int64? = nil) {
        self.threadId = threadId
        self.limit = limit
        self.beforeTimestamp = beforeTimestamp
    }
}

public struct SmsMessageItem: Codable, Equatable, Identifiable, Sendable {
    public var id: String { messageId }
    public let messageId: String
    public let threadId: String
    public let address: String
    public let contactName: String?
    public let body: String
    public let timestamp: Int64
    public let isIncoming: Bool
    public let isMms: Bool
    public let status: String
    public let attachmentMimeTypes: [String]

    public init(
        messageId: String,
        threadId: String,
        address: String,
        contactName: String? = nil,
        body: String,
        timestamp: Int64,
        isIncoming: Bool,
        isMms: Bool,
        status: String,
        attachmentMimeTypes: [String] = []
    ) {
        self.messageId = messageId
        self.threadId = threadId
        self.address = address
        self.contactName = contactName
        self.body = body
        self.timestamp = timestamp
        self.isIncoming = isIncoming
        self.isMms = isMms
        self.status = status
        self.attachmentMimeTypes = attachmentMimeTypes
    }
}

public struct SmsMessagesResponsePayload: Codable, Sendable {
    public let threadId: String
    public let messages: [SmsMessageItem]

    public init(threadId: String, messages: [SmsMessageItem]) {
        self.threadId = threadId
        self.messages = messages
    }
}

public struct SmsSendPayload: Codable, Sendable {
    public let requestId: String
    public let address: String
    public let body: String
    public let threadId: String?
    public let simSlot: Int?

    public init(
        requestId: String = UUID().uuidString,
        address: String,
        body: String,
        threadId: String? = nil,
        simSlot: Int? = nil
    ) {
        self.requestId = requestId
        self.address = address
        self.body = body
        self.threadId = threadId
        self.simSlot = simSlot
    }
}

public struct SmsSendResultPayload: Codable, Sendable {
    public let requestId: String
    public let success: Bool
    public let messageId: String?
    public let threadId: String?
    public let errorMessage: String?

    public init(
        requestId: String,
        success: Bool,
        messageId: String? = nil,
        threadId: String? = nil,
        errorMessage: String? = nil
    ) {
        self.requestId = requestId
        self.success = success
        self.messageId = messageId
        self.threadId = threadId
        self.errorMessage = errorMessage
    }
}

// MARK: - Call Payloads

public struct CallStatePayload: Codable, Equatable, Sendable {
    public let callId: String
    public let state: String
    public let phoneNumber: String
    public let contactName: String?
    public let isIncoming: Bool
    public let startedAt: Int64?
    public let isMuted: Bool

    public init(
        callId: String,
        state: String,
        phoneNumber: String,
        contactName: String? = nil,
        isIncoming: Bool,
        startedAt: Int64? = nil,
        isMuted: Bool = false
    ) {
        self.callId = callId
        self.state = state
        self.phoneNumber = phoneNumber
        self.contactName = contactName
        self.isIncoming = isIncoming
        self.startedAt = startedAt
        self.isMuted = isMuted
    }
}

public struct CallDialPayload: Codable, Sendable {
    public let phoneNumber: String
    public let simSlot: Int?
    public let confirmed: Bool

    public init(phoneNumber: String, simSlot: Int? = nil, confirmed: Bool = true) {
        self.phoneNumber = phoneNumber
        self.simSlot = simSlot
        self.confirmed = confirmed
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.phoneNumber = try c.decode(String.self, forKey: .phoneNumber)
        self.simSlot = try c.decodeIfPresent(Int.self, forKey: .simSlot)
        self.confirmed = try c.decodeIfPresent(Bool.self, forKey: .confirmed) ?? true
    }
}

public struct CallAnswerPayload: Codable, Sendable {
    public let callId: String?
    public init(callId: String? = nil) { self.callId = callId }
}

public struct CallDeclinePayload: Codable, Sendable {
    public let callId: String?
    public let rejectSms: String?

    public init(callId: String? = nil, rejectSms: String? = nil) {
        self.callId = callId
        self.rejectSms = rejectSms
    }
}

public struct CallEndPayload: Codable, Sendable {
    public let callId: String?
    public init(callId: String? = nil) { self.callId = callId }
}

public struct CallMutePayload: Codable, Sendable {
    public let muted: Bool
    public init(muted: Bool) { self.muted = muted }
}

public struct CallMissedAlertPayload: Codable, Equatable, Identifiable, Sendable {
    public var id: String { callId }
    public let callId: String
    public let phoneNumber: String
    public let contactName: String?
    public let timestamp: Int64

    public init(
        callId: String,
        phoneNumber: String,
        contactName: String? = nil,
        timestamp: Int64
    ) {
        self.callId = callId
        self.phoneNumber = phoneNumber
        self.contactName = contactName
        self.timestamp = timestamp
    }
}

// MARK: - Media, Presentation, Find My Phone, Clipboard, Files, Photo Backup, Link, Battery/DND, AV

public struct MediaStatePayload: Codable, Equatable, Sendable {
    public let isPlaying: Bool
    public let title: String
    public let artist: String
    public let album: String
    public let appName: String
    public let positionMs: Int64
    public let durationMs: Int64
    public let volumePercent: Int
    public let artworkBase64: String?

    public init(
        isPlaying: Bool,
        title: String,
        artist: String,
        album: String,
        appName: String,
        positionMs: Int64,
        durationMs: Int64,
        volumePercent: Int,
        artworkBase64: String? = nil
    ) {
        self.isPlaying = isPlaying
        self.title = title
        self.artist = artist
        self.album = album
        self.appName = appName
        self.positionMs = positionMs
        self.durationMs = durationMs
        self.volumePercent = volumePercent
        self.artworkBase64 = artworkBase64
    }
}

public struct MediaCommandPayload: Codable, Sendable {
    public let command: String
    public let value: Int64?

    public init(command: String, value: Int64? = nil) {
        self.command = command
        self.value = value
    }
}

public struct PresentationCommandPayload: Codable, Sendable {
    public let action: String
    public let normX: Double?
    public let normY: Double?

    public init(action: String, normX: Double? = nil, normY: Double? = nil) {
        self.action = action
        self.normX = normX
        self.normY = normY
    }
}

public struct PresentationStatePayload: Codable, Sendable {
    public let active: Bool
    public let appName: String
    public let slideIndex: Int?
    public let totalSlides: Int?
    public let speakerNotes: String?

    public init(
        active: Bool,
        appName: String,
        slideIndex: Int? = nil,
        totalSlides: Int? = nil,
        speakerNotes: String? = nil
    ) {
        self.active = active
        self.appName = appName
        self.slideIndex = slideIndex
        self.totalSlides = totalSlides
        self.speakerNotes = speakerNotes
    }
}

public struct FindPhoneRingPayload: Codable, Sendable {
    public let durationSeconds: Int
    public let maxVolume: Bool
    public let flashTorch: Bool
    public let message: String?

    public init(durationSeconds: Int = 30, maxVolume: Bool = true, flashTorch: Bool = true, message: String? = nil) {
        self.durationSeconds = durationSeconds
        self.maxVolume = maxVolume
        self.flashTorch = flashTorch
        self.message = message
    }
}

public struct FindPhoneStopPayload: Codable, Sendable {
    public let reason: String?
    public init(reason: String? = nil) { self.reason = reason }
}

public struct FindPhoneAckPayload: Codable, Sendable {
    public let ringing: Bool
    public let batteryLevel: Int?
    public init(ringing: Bool, batteryLevel: Int? = nil) {
        self.ringing = ringing
        self.batteryLevel = batteryLevel
    }
}

public struct ClipboardPushPayload: Codable, Equatable, Identifiable, Sendable {
    public var id: String { entryId }
    public let entryId: String
    public let mimeType: String
    public let text: String?
    public let imageBase64: String?
    public let timestamp: Int64
    public let sourceApp: String?

    public init(
        entryId: String = UUID().uuidString,
        mimeType: String,
        text: String? = nil,
        imageBase64: String? = nil,
        timestamp: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
        sourceApp: String? = nil
    ) {
        self.entryId = entryId
        self.mimeType = mimeType
        self.text = text
        self.imageBase64 = imageBase64
        self.timestamp = timestamp
        self.sourceApp = sourceApp
    }
}

public struct ClipboardSyncRequestPayload: Codable, Sendable {
    public let limit: Int
    public init(limit: Int = 50) { self.limit = limit }
}

public struct ClipboardHistoryResponsePayload: Codable, Sendable {
    public let entries: [ClipboardPushPayload]
    public init(entries: [ClipboardPushPayload]) { self.entries = entries }
}

public struct FileOfferPayload: Codable, Sendable {
    public let transferId: String
    public let fileName: String
    public let relativePath: String?
    public let mimeType: String
    public let sizeBytes: Int64
    public let sha256: String
    public let filePort: Int
    public let batchId: String?

    public init(
        transferId: String,
        fileName: String,
        relativePath: String? = nil,
        mimeType: String,
        sizeBytes: Int64,
        sha256: String,
        filePort: Int = Int(DroidLinkPorts.filePort),
        batchId: String? = nil
    ) {
        self.transferId = transferId
        self.fileName = fileName
        self.relativePath = relativePath
        self.mimeType = mimeType
        self.sizeBytes = sizeBytes
        self.sha256 = sha256
        self.filePort = filePort
        self.batchId = batchId
    }
}

public struct FileAcceptPayload: Codable, Sendable {
    public let transferId: String
    public let resumeOffset: Int64
    public init(transferId: String, resumeOffset: Int64 = 0) {
        self.transferId = transferId
        self.resumeOffset = resumeOffset
    }
}

public struct FileRejectPayload: Codable, Sendable {
    public let transferId: String
    public let reason: String
    public init(transferId: String, reason: String) {
        self.transferId = transferId
        self.reason = reason
    }
}

public struct FileProgressPayload: Codable, Sendable {
    public let transferId: String
    public let bytesTransferred: Int64
    public let totalBytes: Int64
    public init(transferId: String, bytesTransferred: Int64, totalBytes: Int64) {
        self.transferId = transferId
        self.bytesTransferred = bytesTransferred
        self.totalBytes = totalBytes
    }
}

public struct FileCompletePayload: Codable, Sendable {
    public let transferId: String
    public let success: Bool
    public let savedPath: String?
    public let sha256: String?
    public let errorMessage: String?

    public init(
        transferId: String,
        success: Bool,
        savedPath: String? = nil,
        sha256: String? = nil,
        errorMessage: String? = nil
    ) {
        self.transferId = transferId
        self.success = success
        self.savedPath = savedPath
        self.sha256 = sha256
        self.errorMessage = errorMessage
    }
}

public struct FolderSyncFileEntry: Codable, Equatable, Sendable {
    public let relativePath: String
    public let sizeBytes: Int64
    public let modifiedMs: Int64
    public let sha256: String
    public let deleted: Bool

    public init(
        relativePath: String,
        sizeBytes: Int64,
        modifiedMs: Int64,
        sha256: String,
        deleted: Bool = false
    ) {
        self.relativePath = relativePath
        self.sizeBytes = sizeBytes
        self.modifiedMs = modifiedMs
        self.sha256 = sha256
        self.deleted = deleted
    }
}

public struct FolderSyncManifestPayload: Codable, Sendable {
    public let syncRootId: String
    public let rootName: String
    public let files: [FolderSyncFileEntry]

    public init(syncRootId: String, rootName: String, files: [FolderSyncFileEntry]) {
        self.syncRootId = syncRootId
        self.rootName = rootName
        self.files = files
    }
}

public struct FolderSyncDiffPayload: Codable, Sendable {
    public let syncRootId: String
    public let requestedPaths: [String]
    public let deletePaths: [String]

    public init(syncRootId: String, requestedPaths: [String], deletePaths: [String] = []) {
        self.syncRootId = syncRootId
        self.requestedPaths = requestedPaths
        self.deletePaths = deletePaths
    }
}

public struct PhotoBackupStatusPayload: Codable, Sendable {
    public let enabled: Bool
    public let pendingCount: Int
    public let backedUpCount: Int
    public let lastBackupTimestamp: Int64?
    public let wifiOnly: Bool

    public init(
        enabled: Bool,
        pendingCount: Int,
        backedUpCount: Int,
        lastBackupTimestamp: Int64? = nil,
        wifiOnly: Bool = true
    ) {
        self.enabled = enabled
        self.pendingCount = pendingCount
        self.backedUpCount = backedUpCount
        self.lastBackupTimestamp = lastBackupTimestamp
        self.wifiOnly = wifiOnly
    }
}

public struct PhotoBackupRequestPayload: Codable, Sendable {
    public let sinceTimestamp: Int64?
    public let maxItems: Int
    public init(sinceTimestamp: Int64? = nil, maxItems: Int = 50) {
        self.sinceTimestamp = sinceTimestamp
        self.maxItems = maxItems
    }
}

public struct PhotoBackupOfferPayload: Codable, Sendable {
    public let mediaId: String
    public let transferId: String
    public let fileName: String
    public let mimeType: String
    public let sizeBytes: Int64
    public let takenAt: Int64
    public let sha256: String
    public let bucketName: String

    public init(
        mediaId: String,
        transferId: String,
        fileName: String,
        mimeType: String,
        sizeBytes: Int64,
        takenAt: Int64,
        sha256: String,
        bucketName: String
    ) {
        self.mediaId = mediaId
        self.transferId = transferId
        self.fileName = fileName
        self.mimeType = mimeType
        self.sizeBytes = sizeBytes
        self.takenAt = takenAt
        self.sha256 = sha256
        self.bucketName = bucketName
    }
}

public struct PhotoBackupAckPayload: Codable, Sendable {
    public let mediaId: String
    public let transferId: String
    public let alreadyExists: Bool
    public let accepted: Bool

    public init(mediaId: String, transferId: String, alreadyExists: Bool, accepted: Bool) {
        self.mediaId = mediaId
        self.transferId = transferId
        self.alreadyExists = alreadyExists
        self.accepted = accepted
    }
}

public struct OpenLinkPayload: Codable, Sendable {
    public let url: String
    public let title: String?
    public let openInBackground: Bool

    public init(url: String, title: String? = nil, openInBackground: Bool = false) {
        self.url = url
        self.title = title
        self.openInBackground = openInBackground
    }
}

public struct BatteryStatusPayload: Codable, Equatable, Sendable {
    public let levelPercent: Int
    public let isCharging: Bool
    public let isPowerSave: Bool
    public let temperatureC: Double?
    public let estimatedMinutesRemaining: Int?

    public init(
        levelPercent: Int,
        isCharging: Bool,
        isPowerSave: Bool = false,
        temperatureC: Double? = nil,
        estimatedMinutesRemaining: Int? = nil
    ) {
        self.levelPercent = levelPercent
        self.isCharging = isCharging
        self.isPowerSave = isPowerSave
        self.temperatureC = temperatureC
        self.estimatedMinutesRemaining = estimatedMinutesRemaining
    }
}

public struct DndStatePayload: Codable, Equatable, Sendable {
    public let enabled: Bool
    public let mode: String
    public let untilTimestamp: Int64?

    public init(enabled: Bool, mode: String, untilTimestamp: Int64? = nil) {
        self.enabled = enabled
        self.mode = mode
        self.untilTimestamp = untilTimestamp
    }
}

public struct DndSetPayload: Codable, Sendable {
    public let enabled: Bool
    public let mode: String
    public let durationMinutes: Int?

    public init(enabled: Bool, mode: String, durationMinutes: Int? = nil) {
        self.enabled = enabled
        self.mode = mode
        self.durationMinutes = durationMinutes
    }
}

public struct AvStreamStartPayload: Codable, Sendable {
    public let sessionId: String
    public let video: Bool
    public let audio: Bool
    public let cameraFacing: String
    public let width: Int
    public let height: Int
    public let fps: Int
    public let bitrateKbps: Int
    public let pixelFormat: String
    public let orientationDegrees: Int
    public let framingVersion: Int
    public let resolutionPreset: String?

    public init(
        sessionId: String,
        video: Bool,
        audio: Bool,
        cameraFacing: String,
        width: Int,
        height: Int,
        fps: Int,
        bitrateKbps: Int,
        pixelFormat: String = "h264",
        orientationDegrees: Int = 0,
        framingVersion: Int = 2,
        resolutionPreset: String? = nil
    ) {
        self.sessionId = sessionId
        self.video = video
        self.audio = audio
        self.cameraFacing = cameraFacing
        self.width = width
        self.height = height
        self.fps = fps
        self.bitrateKbps = bitrateKbps
        self.pixelFormat = pixelFormat
        self.orientationDegrees = orientationDegrees
        self.framingVersion = framingVersion
        self.resolutionPreset = resolutionPreset
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.sessionId = try c.decodeIfPresent(String.self, forKey: .sessionId) ?? ""
        self.video = try c.decodeIfPresent(Bool.self, forKey: .video) ?? true
        self.audio = try c.decodeIfPresent(Bool.self, forKey: .audio) ?? false
        self.cameraFacing = try c.decodeIfPresent(String.self, forKey: .cameraFacing) ?? "back"
        self.width = try c.decodeIfPresent(Int.self, forKey: .width) ?? 1280
        self.height = try c.decodeIfPresent(Int.self, forKey: .height) ?? 720
        self.fps = try c.decodeIfPresent(Int.self, forKey: .fps) ?? 30
        self.bitrateKbps = try c.decodeIfPresent(Int.self, forKey: .bitrateKbps) ?? 3000
        self.pixelFormat = try c.decodeIfPresent(String.self, forKey: .pixelFormat) ?? "h264"
        self.orientationDegrees = try c.decodeIfPresent(Int.self, forKey: .orientationDegrees) ?? 0
        self.framingVersion = try c.decodeIfPresent(Int.self, forKey: .framingVersion) ?? 1
        self.resolutionPreset = try c.decodeIfPresent(String.self, forKey: .resolutionPreset)
    }
}

public struct AvStreamStopPayload: Codable, Sendable {
    public let sessionId: String
    public let reason: String?

    public init(sessionId: String, reason: String? = nil) {
        self.sessionId = sessionId
        self.reason = reason
    }
}

public struct AvStreamSdpPayload: Codable, Sendable {
    public let sessionId: String
    public let sdp: String

    public init(sessionId: String, sdp: String) {
        self.sessionId = sessionId
        self.sdp = sdp
    }
}

public struct AvStreamIcePayload: Codable, Sendable {
    public let sessionId: String
    public let sdpMid: String
    public let sdpMLineIndex: Int
    public let candidate: String

    public init(sessionId: String, sdpMid: String, sdpMLineIndex: Int, candidate: String) {
        self.sessionId = sessionId
        self.sdpMid = sdpMid
        self.sdpMLineIndex = sdpMLineIndex
        self.candidate = candidate
    }
}

public struct AvStreamConfigPayload: Codable, Sendable {
    public let sessionId: String
    public let cameraFacing: String?
    public let torchEnabled: Bool?
    public let zoomRatio: Double?
    public let micMuted: Bool?
    public let resolutionPreset: String?
    public let orientationDegrees: Int?
    public let fps: Int?
    public let exposureCompensation: Int?
    public let focusNormX: Double?
    public let focusNormY: Double?
    public let orientationLocked: Bool?

    public init(
        sessionId: String,
        cameraFacing: String? = nil,
        torchEnabled: Bool? = nil,
        zoomRatio: Double? = nil,
        micMuted: Bool? = nil,
        resolutionPreset: String? = nil,
        orientationDegrees: Int? = nil,
        fps: Int? = nil,
        exposureCompensation: Int? = nil,
        focusNormX: Double? = nil,
        focusNormY: Double? = nil,
        orientationLocked: Bool? = nil
    ) {
        self.sessionId = sessionId
        self.cameraFacing = cameraFacing
        self.torchEnabled = torchEnabled
        self.zoomRatio = zoomRatio
        self.micMuted = micMuted
        self.resolutionPreset = resolutionPreset
        self.orientationDegrees = orientationDegrees
        self.fps = fps
        self.exposureCompensation = exposureCompensation
        self.focusNormX = focusNormX
        self.focusNormY = focusNormY
        self.orientationLocked = orientationLocked
    }
}

public struct AvStreamTelemetryPayload: Codable, Sendable {
    public let sessionId: String
    public let width: Int
    public let height: Int
    public let fps: Double
    public let bitrateKbps: Int
    public let orientationDegrees: Int
    public let cameraFacing: String
    public let codecName: String

    public init(
        sessionId: String,
        width: Int,
        height: Int,
        fps: Double,
        bitrateKbps: Int,
        orientationDegrees: Int,
        cameraFacing: String,
        codecName: String
    ) {
        self.sessionId = sessionId
        self.width = width
        self.height = height
        self.fps = fps
        self.bitrateKbps = bitrateKbps
        self.orientationDegrees = orientationDegrees
        self.cameraFacing = cameraFacing
        self.codecName = codecName
    }

    private enum CodingKeys: String, CodingKey {
        case sessionId
        case width
        case height
        case fps
        case actualFps
        case bitrateKbps
        case orientationDegrees
        case cameraFacing
        case codecName
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.sessionId = try c.decodeIfPresent(String.self, forKey: .sessionId) ?? ""
        self.width = try c.decodeIfPresent(Int.self, forKey: .width) ?? 0
        self.height = try c.decodeIfPresent(Int.self, forKey: .height) ?? 0
        if let v = try c.decodeIfPresent(Double.self, forKey: .fps) {
            self.fps = v
        } else if let v = try c.decodeIfPresent(Double.self, forKey: .actualFps) {
            self.fps = v
        } else {
            self.fps = 0
        }
        self.bitrateKbps = try c.decodeIfPresent(Int.self, forKey: .bitrateKbps) ?? 0
        self.orientationDegrees = try c.decodeIfPresent(Int.self, forKey: .orientationDegrees) ?? 0
        self.cameraFacing = try c.decodeIfPresent(String.self, forKey: .cameraFacing) ?? "back"
        self.codecName = try c.decodeIfPresent(String.self, forKey: .codecName) ?? "h264"
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(sessionId, forKey: .sessionId)
        try c.encode(width, forKey: .width)
        try c.encode(height, forKey: .height)
        try c.encode(fps, forKey: .fps)
        try c.encode(bitrateKbps, forKey: .bitrateKbps)
        try c.encode(orientationDegrees, forKey: .orientationDegrees)
        try c.encode(cameraFacing, forKey: .cameraFacing)
        try c.encode(codecName, forKey: .codecName)
    }
}

// MARK: - BLE Proximity Chipkao-Transfer Payloads

public struct ProximityHandoffIntentPayload: Codable, Sendable {
    public let handoffId: String
    public let ephemeralTokenHex: String
    public let rssiDbm: Int
    public let payloadKind: String
    public let summaryTitle: String
    public let itemCount: Int
    public let totalBytes: Int64

    public init(
        handoffId: String,
        ephemeralTokenHex: String,
        rssiDbm: Int,
        payloadKind: String,
        summaryTitle: String,
        itemCount: Int = 1,
        totalBytes: Int64 = 0
    ) {
        self.handoffId = handoffId
        self.ephemeralTokenHex = ephemeralTokenHex
        self.rssiDbm = rssiDbm
        self.payloadKind = payloadKind
        self.summaryTitle = summaryTitle
        self.itemCount = itemCount
        self.totalBytes = totalBytes
    }

    private enum CodingKeys: String, CodingKey {
        case handoffId
        case ephemeralTokenHex
        case rssiDbm
        case payloadKind
        case summaryTitle
        case previewTitle
        case itemCount
        case totalBytes
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.handoffId = try c.decode(String.self, forKey: .handoffId)
        self.ephemeralTokenHex = try c.decodeIfPresent(String.self, forKey: .ephemeralTokenHex) ?? ""
        self.rssiDbm = try c.decodeIfPresent(Int.self, forKey: .rssiDbm) ?? -60
        self.payloadKind = try c.decodeIfPresent(String.self, forKey: .payloadKind) ?? "file"
        self.summaryTitle =
            try c.decodeIfPresent(String.self, forKey: .summaryTitle)
            ?? (try c.decodeIfPresent(String.self, forKey: .previewTitle))
            ?? "Nearby Handoff"
        self.itemCount = try c.decodeIfPresent(Int.self, forKey: .itemCount) ?? 1
        self.totalBytes = try c.decodeIfPresent(Int64.self, forKey: .totalBytes) ?? 0
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(handoffId, forKey: .handoffId)
        try c.encode(ephemeralTokenHex, forKey: .ephemeralTokenHex)
        try c.encode(rssiDbm, forKey: .rssiDbm)
        try c.encode(payloadKind, forKey: .payloadKind)
        try c.encode(summaryTitle, forKey: .summaryTitle)
        try c.encode(itemCount, forKey: .itemCount)
        try c.encode(totalBytes, forKey: .totalBytes)
    }
}

public struct PairRevokePayload: Codable, Equatable, Sendable {
    public let reason: String

    public init(reason: String = "Revoked by peer") {
        self.reason = reason
    }

    private enum CodingKeys: String, CodingKey {
        case reason
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.reason = try container.decodeIfPresent(String.self, forKey: .reason) ?? "Revoked by peer"
    }
}

public struct ProximityHandoffConfirmPayload: Codable, Equatable, Sendable {
    public let handoffId: String
    public let accepted: Bool
    public let transferSessionId: String?
    public let reason: String?

    public init(
        handoffId: String,
        accepted: Bool = true,
        transferSessionId: String? = nil,
        reason: String? = nil
    ) {
        self.handoffId = handoffId
        self.accepted = accepted
        self.transferSessionId = transferSessionId
        self.reason = reason
    }

    private enum CodingKeys: String, CodingKey {
        case handoffId
        case accepted
        case transferSessionId
        case transferId
        case reason
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.handoffId = try container.decode(String.self, forKey: .handoffId)
        self.accepted = try container.decodeIfPresent(Bool.self, forKey: .accepted) ?? true
        self.transferSessionId =
            try container.decodeIfPresent(String.self, forKey: .transferSessionId)
            ?? container.decodeIfPresent(String.self, forKey: .transferId)
        self.reason = try container.decodeIfPresent(String.self, forKey: .reason)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(handoffId, forKey: .handoffId)
        try container.encode(accepted, forKey: .accepted)
        try container.encodeIfPresent(transferSessionId, forKey: .transferSessionId)
        try container.encodeIfPresent(reason, forKey: .reason)
    }
}

public struct ProximityHandoffRejectPayload: Codable, Sendable {
    public let handoffId: String
    public let reason: String

    public init(handoffId: String, reason: String) {
        self.handoffId = handoffId
        self.reason = reason
    }
}

public struct ProximityHandoffCancelPayload: Codable, Equatable, Sendable {
    public let handoffId: String
    public let reason: String?

    public init(handoffId: String, reason: String? = nil) {
        self.handoffId = handoffId
        self.reason = reason
    }

    private enum CodingKeys: String, CodingKey {
        case handoffId
        case reason
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.handoffId = try container.decode(String.self, forKey: .handoffId)
        self.reason = try container.decodeIfPresent(String.self, forKey: .reason)
    }
}

// MARK: - Parallel Multi-Stream Chunked Transfer Payloads

public struct ChunkedTransferOfferPayload: Codable, Sendable {
    public let transferId: String
    public let fileName: String
    public let mimeType: String
    public let totalBytes: Int64
    public let chunkSizeBytes: Int
    public let totalChunks: Int
    public let parallelStreams: Int
    public let fileSha256: String
    public let dataPort: Int
    public let senderName: String
    public let relativePath: String?
    public let sessionSecret: String?

    public init(
        transferId: String,
        fileName: String,
        mimeType: String,
        totalBytes: Int64,
        chunkSizeBytes: Int,
        totalChunks: Int,
        parallelStreams: Int,
        fileSha256: String,
        dataPort: Int,
        senderName: String,
        relativePath: String? = nil,
        sessionSecret: String? = nil
    ) {
        self.transferId = transferId
        self.fileName = fileName
        self.mimeType = mimeType
        self.totalBytes = totalBytes
        self.chunkSizeBytes = chunkSizeBytes
        self.totalChunks = totalChunks
        self.parallelStreams = parallelStreams
        self.fileSha256 = fileSha256
        self.dataPort = dataPort
        self.senderName = senderName
        self.relativePath = relativePath
        self.sessionSecret = sessionSecret
    }

    private enum CodingKeys: String, CodingKey {
        case transferId
        case fileName
        case mimeType
        case totalBytes
        case chunkSizeBytes
        case totalChunks
        case parallelStreams
        case fileSha256
        case dataPort
        case transferPort
        case senderName
        case relativePath
        case sessionSecret
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.transferId = try c.decode(String.self, forKey: .transferId)
        self.fileName = try c.decode(String.self, forKey: .fileName)
        self.mimeType = try c.decodeIfPresent(String.self, forKey: .mimeType) ?? "application/octet-stream"
        self.totalBytes = try c.decodeIfPresent(Int64.self, forKey: .totalBytes) ?? 0
        self.chunkSizeBytes = try c.decodeIfPresent(Int.self, forKey: .chunkSizeBytes) ?? 1_048_576
        self.totalChunks = try c.decodeIfPresent(Int.self, forKey: .totalChunks) ?? 1
        self.parallelStreams = try c.decodeIfPresent(Int.self, forKey: .parallelStreams) ?? 4
        self.fileSha256 = try c.decodeIfPresent(String.self, forKey: .fileSha256) ?? ""
        self.dataPort =
            try c.decodeIfPresent(Int.self, forKey: .dataPort)
            ?? (try c.decodeIfPresent(Int.self, forKey: .transferPort))
            ?? Int(DroidLinkPorts.filePort)
        self.senderName = try c.decodeIfPresent(String.self, forKey: .senderName) ?? "Android Peer"
        self.relativePath = try c.decodeIfPresent(String.self, forKey: .relativePath)
        self.sessionSecret = try c.decodeIfPresent(String.self, forKey: .sessionSecret)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(transferId, forKey: .transferId)
        try c.encode(fileName, forKey: .fileName)
        try c.encode(mimeType, forKey: .mimeType)
        try c.encode(totalBytes, forKey: .totalBytes)
        try c.encode(chunkSizeBytes, forKey: .chunkSizeBytes)
        try c.encode(totalChunks, forKey: .totalChunks)
        try c.encode(parallelStreams, forKey: .parallelStreams)
        try c.encode(fileSha256, forKey: .fileSha256)
        try c.encode(dataPort, forKey: .dataPort)
        try c.encode(senderName, forKey: .senderName)
        try c.encodeIfPresent(relativePath, forKey: .relativePath)
        try c.encodeIfPresent(sessionSecret, forKey: .sessionSecret)
    }
}

public struct ChunkedTransferAcceptPayload: Codable, Sendable {
    public let transferId: String
    public let accepted: Bool
    public let dataPort: Int
    public let maxParallelStreams: Int
    public let verifiedChunkIndices: [Int]
    public let reason: String?

    public init(
        transferId: String,
        accepted: Bool,
        dataPort: Int,
        maxParallelStreams: Int = 4,
        verifiedChunkIndices: [Int] = [],
        reason: String? = nil
    ) {
        self.transferId = transferId
        self.accepted = accepted
        self.dataPort = dataPort
        self.maxParallelStreams = maxParallelStreams
        self.verifiedChunkIndices = verifiedChunkIndices
        self.reason = reason
    }
}

public struct ChunkedTransferResumeQueryPayload: Codable, Sendable {
    public let transferId: String
    public init(transferId: String) { self.transferId = transferId }
}

public struct ChunkedTransferResumeBitmapPayload: Codable, Sendable {
    public let transferId: String
    public let verifiedChunkIndices: [Int]
    public let totalChunks: Int

    public init(transferId: String, verifiedChunkIndices: [Int], totalChunks: Int) {
        self.transferId = transferId
        self.verifiedChunkIndices = verifiedChunkIndices
        self.totalChunks = totalChunks
    }
}

public struct ChunkedTransferChunkAckPayload: Codable, Sendable {
    public let transferId: String
    public let chunkIndex: Int
    public let sha256: String
    public let verified: Bool
    public let bytesVerifiedTotal: Int64

    public init(
        transferId: String,
        chunkIndex: Int,
        sha256: String,
        verified: Bool,
        bytesVerifiedTotal: Int64
    ) {
        self.transferId = transferId
        self.chunkIndex = chunkIndex
        self.sha256 = sha256
        self.verified = verified
        self.bytesVerifiedTotal = bytesVerifiedTotal
    }
}

public struct ChunkedTransferPausePayload: Codable, Sendable {
    public let transferId: String
    public let paused: Bool
    public let reason: String?

    public init(transferId: String, paused: Bool, reason: String? = nil) {
        self.transferId = transferId
        self.paused = paused
        self.reason = reason
    }
}

public struct ChunkedTransferCompletePayload: Codable, Sendable {
    public let transferId: String
    public let success: Bool
    public let savedPath: String?
    public let fileSha256: String?
    public let errorMessage: String?

    public init(
        transferId: String,
        success: Bool,
        savedPath: String? = nil,
        fileSha256: String? = nil,
        errorMessage: String? = nil
    ) {
        self.transferId = transferId
        self.success = success
        self.savedPath = savedPath
        self.fileSha256 = fileSha256
        self.errorMessage = errorMessage
    }
}

// MARK: - Multi-Host Profile Sync

public struct HostProfileSyncPayload: Codable, Equatable, Sendable {
    public let deviceId: String
    public let friendlyLabel: String
    public let mdnsHostname: String?
    public let priority: Int

    public init(deviceId: String, friendlyLabel: String, mdnsHostname: String? = nil, priority: Int = 100) {
        self.deviceId = deviceId
        self.friendlyLabel = friendlyLabel
        self.mdnsHostname = mdnsHostname
        self.priority = priority
    }

    private enum CodingKeys: String, CodingKey {
        case deviceId
        case friendlyLabel
        case mdnsHostname
        case priority
        case connectionPriority
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.deviceId = try container.decode(String.self, forKey: .deviceId)
        self.friendlyLabel = try container.decode(String.self, forKey: .friendlyLabel)
        self.mdnsHostname = try container.decodeIfPresent(String.self, forKey: .mdnsHostname)
        self.priority =
            try container.decodeIfPresent(Int.self, forKey: .priority)
            ?? container.decodeIfPresent(Int.self, forKey: .connectionPriority)
            ?? 100
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(deviceId, forKey: .deviceId)
        try container.encode(friendlyLabel, forKey: .friendlyLabel)
        try container.encodeIfPresent(mdnsHostname, forKey: .mdnsHostname)
        try container.encode(priority, forKey: .priority)
    }
}

// MARK: - Phase 2 Payloads (Trackpad, Reverse Audio, Virtual Mic, Proximity Lock/Unlock)

public struct TrackpadStartPayload: Codable, Sendable {
    public let udpPort: Int
    public let sensitivity: Double
    public let naturalScroll: Bool

    public init(udpPort: Int = Int(DroidLinkPorts.trackpadUdpPort), sensitivity: Double = 1.35, naturalScroll: Bool = true) {
        self.udpPort = udpPort
        self.sensitivity = sensitivity
        self.naturalScroll = naturalScroll
    }
}

public struct TrackpadStopPayload: Codable, Sendable {
    public let reason: String?
    public init(reason: String? = nil) { self.reason = reason }
}

public struct TrackpadStatusPayload: Codable, Sendable {
    public let active: Bool
    public let accessibilityGranted: Bool
    public let udpPort: Int
    public let lastRttMs: Int?
    public let guidanceMessage: String?

    public init(
        active: Bool,
        accessibilityGranted: Bool,
        udpPort: Int = Int(DroidLinkPorts.trackpadUdpPort),
        lastRttMs: Int? = nil,
        guidanceMessage: String? = nil
    ) {
        self.active = active
        self.accessibilityGranted = accessibilityGranted
        self.udpPort = udpPort
        self.lastRttMs = lastRttMs
        self.guidanceMessage = guidanceMessage
    }
}

public struct TrackpadPacketFallbackPayload: Codable, Sendable {
    public let binaryBase64: String
    public let seq: Int
    public init(binaryBase64: String, seq: Int = 0) {
        self.binaryBase64 = binaryBase64
        self.seq = seq
    }
}

public struct ReverseAudioStartPayload: Codable, Sendable {
    public let sessionId: String
    public let targetHost: String
    public let targetUdpPort: Int
    public let preferredCodec: String
    public let sampleRateHz: Int
    public let channels: Int
    public let frameDurationMs: Int
    public let jitterTargetMs: Int

    public init(
        sessionId: String,
        targetHost: String,
        targetUdpPort: Int = Int(DroidLinkPorts.reverseAudioPort),
        preferredCodec: String = "opus",
        sampleRateHz: Int = 48_000,
        channels: Int = 2,
        frameDurationMs: Int = 10,
        jitterTargetMs: Int = 30
    ) {
        self.sessionId = sessionId
        self.targetHost = targetHost
        self.targetUdpPort = targetUdpPort
        self.preferredCodec = preferredCodec
        self.sampleRateHz = sampleRateHz
        self.channels = channels
        self.frameDurationMs = frameDurationMs
        self.jitterTargetMs = jitterTargetMs
    }
}

public struct ReverseAudioStopPayload: Codable, Sendable {
    public let sessionId: String
    public let reason: String?
    public init(sessionId: String, reason: String? = nil) {
        self.sessionId = sessionId
        self.reason = reason
    }
}

public struct ReverseAudioConfigPayload: Codable, Sendable {
    public let sessionId: String
    public let volume: Double?
    public let muted: Bool?
    public let jitterTargetMs: Int?

    public init(sessionId: String, volume: Double? = nil, muted: Bool? = nil, jitterTargetMs: Int? = nil) {
        self.sessionId = sessionId
        self.volume = volume
        self.muted = muted
        self.jitterTargetMs = jitterTargetMs
    }
}

public struct ReverseAudioTelemetryPayload: Codable, Sendable {
    public let sessionId: String
    public let codec: String
    public let sampleRateHz: Int
    public let channels: Int
    public let bitrateKbps: Int
    public let jitterMs: Double
    public let droppedPackets: Int
    public let screenCaptureGranted: Bool

    public init(
        sessionId: String,
        codec: String,
        sampleRateHz: Int = 48_000,
        channels: Int = 2,
        bitrateKbps: Int = 0,
        jitterMs: Double = 0,
        droppedPackets: Int = 0,
        screenCaptureGranted: Bool = true
    ) {
        self.sessionId = sessionId
        self.codec = codec
        self.sampleRateHz = sampleRateHz
        self.channels = channels
        self.bitrateKbps = bitrateKbps
        self.jitterMs = jitterMs
        self.droppedPackets = droppedPackets
        self.screenCaptureGranted = screenCaptureGranted
    }
}

public struct VirtualMicStatusPayload: Codable, Sendable {
    public let driverInstalled: Bool
    public let coreAudioRegistered: Bool
    public let deviceName: String
    public let isStreamingAudio: Bool
    public let sampleRateHz: Int

    public init(
        driverInstalled: Bool,
        coreAudioRegistered: Bool,
        deviceName: String = "DroidLink Virtual Mic",
        isStreamingAudio: Bool = false,
        sampleRateHz: Int = 48_000
    ) {
        self.driverInstalled = driverInstalled
        self.coreAudioRegistered = coreAudioRegistered
        self.deviceName = deviceName
        self.isStreamingAudio = isStreamingAudio
        self.sampleRateHz = sampleRateHz
    }
}

public struct ProximityLockConfigPayload: Codable, Sendable {
    public let autoLockEnabled: Bool
    public let autoUnlockEnabled: Bool
    public let nearThresholdDbm: Double
    public let farThresholdDbm: Double
    public let awayGraceSeconds: Int
    public let requireBiometricForUnlock: Bool

    public init(
        autoLockEnabled: Bool = false,
        autoUnlockEnabled: Bool = false,
        nearThresholdDbm: Double = -58.0,
        farThresholdDbm: Double = -76.0,
        awayGraceSeconds: Int = 10,
        requireBiometricForUnlock: Bool = true
    ) {
        self.autoLockEnabled = autoLockEnabled
        self.autoUnlockEnabled = autoUnlockEnabled
        self.nearThresholdDbm = nearThresholdDbm
        self.farThresholdDbm = farThresholdDbm
        self.awayGraceSeconds = awayGraceSeconds
        self.requireBiometricForUnlock = requireBiometricForUnlock
    }
}

public struct ProximityLockStatusPayload: Codable, Sendable {
    public let state: String
    public let rawRssiDbm: Int?
    public let filteredRssiDbm: Double?
    public let awayCountdownSeconds: Int
    public let macScreenLocked: Bool
    public let keychainUnlockConfigured: Bool

    public init(
        state: String,
        rawRssiDbm: Int? = nil,
        filteredRssiDbm: Double? = nil,
        awayCountdownSeconds: Int = 0,
        macScreenLocked: Bool = false,
        keychainUnlockConfigured: Bool = false
    ) {
        self.state = state
        self.rawRssiDbm = rawRssiDbm
        self.filteredRssiDbm = filteredRssiDbm
        self.awayCountdownSeconds = awayCountdownSeconds
        self.macScreenLocked = macScreenLocked
        self.keychainUnlockConfigured = keychainUnlockConfigured
    }
}

public struct ProximityUnlockChallengePayload: Codable, Sendable {
    public let challengeId: String
    public let nonceHex: String
    public let macDeviceId: String
    public let macName: String
    public let issuedAtMs: Int64
    public let expiresAtMs: Int64
    public let requireBiometric: Bool

    public init(
        challengeId: String,
        nonceHex: String,
        macDeviceId: String,
        macName: String,
        issuedAtMs: Int64,
        expiresAtMs: Int64,
        requireBiometric: Bool = true
    ) {
        self.challengeId = challengeId
        self.nonceHex = nonceHex
        self.macDeviceId = macDeviceId
        self.macName = macName
        self.issuedAtMs = issuedAtMs
        self.expiresAtMs = expiresAtMs
        self.requireBiometric = requireBiometric
    }
}

public struct ProximityUnlockResponsePayload: Codable, Sendable {
    public let challengeId: String
    public let approved: Bool
    public let biometricVerified: Bool
    public let hmacSignatureHex: String
    public let respondedAtMs: Int64
    public let reason: String?

    public init(
        challengeId: String,
        approved: Bool,
        biometricVerified: Bool,
        hmacSignatureHex: String = "",
        respondedAtMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
        reason: String? = nil
    ) {
        self.challengeId = challengeId
        self.approved = approved
        self.biometricVerified = biometricVerified
        self.hmacSignatureHex = hmacSignatureHex
        self.respondedAtMs = respondedAtMs
        self.reason = reason
    }
}

// MARK: - Phase 3 Payloads (Productivity & Sync)

public struct InstalledAppInfo: Codable, Equatable, Identifiable, Sendable {
    public var id: String { packageName }
    public let packageName: String
    public let appName: String
    public var allowed: Bool
    public let iconBase64: String?
    public let updatedAtMs: Int64

    public init(
        packageName: String,
        appName: String,
        allowed: Bool = true,
        iconBase64: String? = nil,
        updatedAtMs: Int64 = 0
    ) {
        self.packageName = packageName
        self.appName = appName
        self.allowed = allowed
        self.iconBase64 = iconBase64
        self.updatedAtMs = updatedAtMs
    }
}

public struct InstalledAppsRequestPayload: Codable, Sendable {
    public let includeIcons: Bool
    public init(includeIcons: Bool = true) { self.includeIcons = includeIcons }
}

public struct InstalledAppsResponsePayload: Codable, Sendable {
    public let apps: [InstalledAppInfo]
    public init(apps: [InstalledAppInfo]) { self.apps = apps }
}

public struct NotificationFilterRule: Codable, Equatable, Sendable {
    public let packageName: String
    public let allowed: Bool
    public let updatedAtMs: Int64

    public init(packageName: String, allowed: Bool, updatedAtMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) {
        self.packageName = packageName
        self.allowed = allowed
        self.updatedAtMs = updatedAtMs
    }
}

public struct NotificationFilterSyncPayload: Codable, Sendable {
    public let rules: [NotificationFilterRule]
    public let replaceAll: Bool

    public init(rules: [NotificationFilterRule], replaceAll: Bool = false) {
        self.rules = rules
        self.replaceAll = replaceAll
    }
}

public struct CallHistoryRequestPayload: Codable, Sendable {
    public let limit: Int
    public let offset: Int

    public init(limit: Int = 50, offset: Int = 0) {
        self.limit = limit
        self.offset = offset
    }
}

public struct CallHistoryEntry: Codable, Equatable, Identifiable, Sendable {
    public var id: String { callId }
    public let callId: String
    public let phoneNumber: String
    public let contactName: String?
    public let callType: String
    public let timestamp: Int64
    public let durationSeconds: Int64

    public init(
        callId: String,
        phoneNumber: String,
        contactName: String? = nil,
        callType: String,
        timestamp: Int64,
        durationSeconds: Int64 = 0
    ) {
        self.callId = callId
        self.phoneNumber = phoneNumber
        self.contactName = contactName
        self.callType = callType
        self.timestamp = timestamp
        self.durationSeconds = durationSeconds
    }
}

public struct CallHistoryResponsePayload: Codable, Sendable {
    public let entries: [CallHistoryEntry]
    public let offset: Int
    public let limit: Int
    public let hasMore: Bool
    public let permissionGranted: Bool

    public init(
        entries: [CallHistoryEntry],
        offset: Int = 0,
        limit: Int = 50,
        hasMore: Bool = false,
        permissionGranted: Bool = true
    ) {
        self.entries = entries
        self.offset = offset
        self.limit = limit
        self.hasMore = hasMore
        self.permissionGranted = permissionGranted
    }
}

public struct CallDialResultPayload: Codable, Equatable, Sendable {
    public let phoneNumber: String
    public let accepted: Bool
    public let awaitingConfirmation: Bool
    public let permissionMissing: Bool
    public let message: String?

    public init(
        phoneNumber: String,
        accepted: Bool,
        awaitingConfirmation: Bool = false,
        permissionMissing: Bool = false,
        message: String? = nil
    ) {
        self.phoneNumber = phoneNumber
        self.accepted = accepted
        self.awaitingConfirmation = awaitingConfirmation
        self.permissionMissing = permissionMissing
        self.message = message
    }
}

public struct DndSyncConfigPayload: Codable, Equatable, Sendable {
    public let direction: String
    public init(direction: String = "bidirectional") { self.direction = direction }
}

public struct StorageStatusRequestPayload: Codable, Sendable {
    public let includeMediaEstimate: Bool
    public init(includeMediaEstimate: Bool = true) { self.includeMediaEstimate = includeMediaEstimate }
}

public struct StorageStatusPayload: Codable, Equatable, Sendable {
    public let internalTotalBytes: Int64
    public let internalUsedBytes: Int64
    public let internalFreeBytes: Int64
    public let externalTotalBytes: Int64
    public let externalUsedBytes: Int64
    public let externalFreeBytes: Int64
    public let photosMediaBytes: Int64
    public let batteryLevelPercent: Int
    public let isCharging: Bool
    public let batteryHealth: String
    public let temperatureC: Double?
    public let lowBatteryThresholdPercent: Int
    public let sampledAtMs: Int64

    public init(
        internalTotalBytes: Int64,
        internalUsedBytes: Int64,
        internalFreeBytes: Int64,
        externalTotalBytes: Int64 = 0,
        externalUsedBytes: Int64 = 0,
        externalFreeBytes: Int64 = 0,
        photosMediaBytes: Int64 = 0,
        batteryLevelPercent: Int = 100,
        isCharging: Bool = false,
        batteryHealth: String = "good",
        temperatureC: Double? = nil,
        lowBatteryThresholdPercent: Int = 15,
        sampledAtMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) {
        self.internalTotalBytes = internalTotalBytes
        self.internalUsedBytes = internalUsedBytes
        self.internalFreeBytes = internalFreeBytes
        self.externalTotalBytes = externalTotalBytes
        self.externalUsedBytes = externalUsedBytes
        self.externalFreeBytes = externalFreeBytes
        self.photosMediaBytes = photosMediaBytes
        self.batteryLevelPercent = batteryLevelPercent
        self.isCharging = isCharging
        self.batteryHealth = batteryHealth
        self.temperatureC = temperatureC
        self.lowBatteryThresholdPercent = lowBatteryThresholdPercent
        self.sampledAtMs = sampledAtMs
    }
}

public struct LowBatteryAlertPayload: Codable, Equatable, Sendable {
    public let levelPercent: Int
    public let thresholdPercent: Int
    public let isCharging: Bool
    public let temperatureC: Double?
    public let cycleId: String
    public let timestampMs: Int64

    public init(
        levelPercent: Int,
        thresholdPercent: Int = 15,
        isCharging: Bool = false,
        temperatureC: Double? = nil,
        cycleId: String,
        timestampMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) {
        self.levelPercent = levelPercent
        self.thresholdPercent = thresholdPercent
        self.isCharging = isCharging
        self.temperatureC = temperatureC
        self.cycleId = cycleId
        self.timestampMs = timestampMs
    }
}

public struct PinnedSnippetItem: Codable, Equatable, Identifiable, Sendable {
    public var id: String { snippetId }
    public let snippetId: String
    public let title: String
    public let text: String
    public let updatedAtMs: Int64
    public let isDeleted: Bool

    public init(
        snippetId: String = UUID().uuidString,
        title: String,
        text: String,
        updatedAtMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
        isDeleted: Bool = false
    ) {
        self.snippetId = snippetId
        self.title = title
        self.text = text
        self.updatedAtMs = updatedAtMs
        self.isDeleted = isDeleted
    }
}

public struct ClipboardPinnedSyncPayload: Codable, Sendable {
    public let snippets: [PinnedSnippetItem]
    public let fullSync: Bool

    public init(snippets: [PinnedSnippetItem], fullSync: Bool = false) {
        self.snippets = snippets
        self.fullSync = fullSync
    }
}

public struct ClipboardFileHandlePayload: Codable, Equatable, Identifiable, Sendable {
    public var id: String { handleId }
    public let handleId: String
    public let fileName: String
    public let mimeType: String
    public let sizeBytes: Int64
    public let sha256: String
    public let sourcePlatform: String
    public let createdAtMs: Int64

    public init(
        handleId: String = UUID().uuidString,
        fileName: String,
        mimeType: String,
        sizeBytes: Int64,
        sha256: String,
        sourcePlatform: String,
        createdAtMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) {
        self.handleId = handleId
        self.fileName = fileName
        self.mimeType = mimeType
        self.sizeBytes = sizeBytes
        self.sha256 = sha256
        self.sourcePlatform = sourcePlatform
        self.createdAtMs = createdAtMs
    }
}

public struct ClipboardFilePullPayload: Codable, Sendable {
    public let handleId: String
    public let transferId: String?

    public init(handleId: String, transferId: String? = nil) {
        self.handleId = handleId
        self.transferId = transferId
    }
}

public struct FindMacRingPayload: Codable, Sendable {
    public let durationSeconds: Int
    public let overrideMute: Bool
    public let message: String?

    public init(durationSeconds: Int = 45, overrideMute: Bool = true, message: String? = nil) {
        self.durationSeconds = durationSeconds
        self.overrideMute = overrideMute
        self.message = message
    }
}

public struct FindMacStopPayload: Codable, Sendable {
    public let reason: String?
    public init(reason: String? = nil) { self.reason = reason }
}

public struct FindMacAckPayload: Codable, Equatable, Sendable {
    public let ringing: Bool
    public let previousVolumePercent: Int?
    public let wasMuted: Bool?

    public init(ringing: Bool, previousVolumePercent: Int? = nil, wasMuted: Bool? = nil) {
        self.ringing = ringing
        self.previousVolumePercent = previousVolumePercent
        self.wasMuted = wasMuted
    }
}

public struct ScreenshotPushPayload: Codable, Equatable, Identifiable, Sendable {
    public var id: String { screenshotId }
    public let screenshotId: String
    public let fileName: String
    public let mimeType: String
    public let sizeBytes: Int64
    public let timestampMs: Int64
    public let previewBase64: String?
    public let imageBase64: String?
    public let transferId: String?
    public let autoCopyToClipboard: Bool

    public init(
        screenshotId: String,
        fileName: String,
        mimeType: String = "image/png",
        sizeBytes: Int64,
        timestampMs: Int64,
        previewBase64: String? = nil,
        imageBase64: String? = nil,
        transferId: String? = nil,
        autoCopyToClipboard: Bool = true
    ) {
        self.screenshotId = screenshotId
        self.fileName = fileName
        self.mimeType = mimeType
        self.sizeBytes = sizeBytes
        self.timestampMs = timestampMs
        self.previewBase64 = previewBase64
        self.imageBase64 = imageBase64
        self.transferId = transferId
        self.autoCopyToClipboard = autoCopyToClipboard
    }
}

public struct ScreenshotConfigPayload: Codable, Equatable, Sendable {
    public let enabled: Bool
    public let autoCopyToClipboard: Bool

    public init(enabled: Bool = true, autoCopyToClipboard: Bool = true) {
        self.enabled = enabled
        self.autoCopyToClipboard = autoCopyToClipboard
    }
}

public struct QuickNoteItem: Codable, Equatable, Identifiable, Sendable {
    public var id: String { noteId }
    public let noteId: String
    public var title: String
    public var bodyMarkdown: String
    public var updatedAtMs: Int64
    public let createdAtMs: Int64
    public var isPinned: Bool
    public var isDeleted: Bool
    public let authorDeviceId: String

    public init(
        noteId: String = UUID().uuidString,
        title: String,
        bodyMarkdown: String,
        updatedAtMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
        createdAtMs: Int64? = nil,
        isPinned: Bool = false,
        isDeleted: Bool = false,
        authorDeviceId: String = ""
    ) {
        self.noteId = noteId
        self.title = title
        self.bodyMarkdown = bodyMarkdown
        self.updatedAtMs = updatedAtMs
        self.createdAtMs = createdAtMs ?? updatedAtMs
        self.isPinned = isPinned
        self.isDeleted = isDeleted
        self.authorDeviceId = authorDeviceId
    }
}

public struct NotesSyncRequestPayload: Codable, Sendable {
    public let sinceTimestampMs: Int64?
    public init(sinceTimestampMs: Int64? = nil) { self.sinceTimestampMs = sinceTimestampMs }
}

public struct NotesSyncResponsePayload: Codable, Sendable {
    public let notes: [QuickNoteItem]
    public init(notes: [QuickNoteItem]) { self.notes = notes }
}

public struct NoteUpsertPayload: Codable, Sendable {
    public let note: QuickNoteItem
    public init(note: QuickNoteItem) { self.note = note }
}

public struct NoteDeletePayload: Codable, Sendable {
    public let noteId: String
    public let deletedAtMs: Int64

    public init(noteId: String, deletedAtMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) {
        self.noteId = noteId
        self.deletedAtMs = deletedAtMs
    }
}

public struct ScheduledBackupConfigPayload: Codable, Equatable, Sendable {
    public let enabled: Bool
    public let windowStartHour: Int
    public let windowStartMinute: Int
    public let windowEndHour: Int
    public let windowEndMinute: Int
    public let wifiOnly: Bool
    public let requiresCharging: Bool
    public let includePhotos: Bool
    public let includeFolders: Bool

    public init(
        enabled: Bool = false,
        windowStartHour: Int = 23,
        windowStartMinute: Int = 0,
        windowEndHour: Int = 6,
        windowEndMinute: Int = 0,
        wifiOnly: Bool = true,
        requiresCharging: Bool = true,
        includePhotos: Bool = true,
        includeFolders: Bool = true
    ) {
        self.enabled = enabled
        self.windowStartHour = windowStartHour
        self.windowStartMinute = windowStartMinute
        self.windowEndHour = windowEndHour
        self.windowEndMinute = windowEndMinute
        self.wifiOnly = wifiOnly
        self.requiresCharging = requiresCharging
        self.includePhotos = includePhotos
        self.includeFolders = includeFolders
    }
}

public struct BackupManifestEntryPayload: Codable, Equatable, Identifiable, Sendable {
    public var id: String { mediaKey }
    public let mediaKey: String
    public let fileName: String
    public let relativePath: String
    public let sha256: String
    public let sizeBytes: Int64
    public let modifiedMs: Int64
    public let backedUpAtMs: Int64

    public init(
        mediaKey: String,
        fileName: String,
        relativePath: String,
        sha256: String,
        sizeBytes: Int64,
        modifiedMs: Int64,
        backedUpAtMs: Int64
    ) {
        self.mediaKey = mediaKey
        self.fileName = fileName
        self.relativePath = relativePath
        self.sha256 = sha256
        self.sizeBytes = sizeBytes
        self.modifiedMs = modifiedMs
        self.backedUpAtMs = backedUpAtMs
    }
}

public struct ScheduledBackupManifestSyncPayload: Codable, Sendable {
    public let entries: [BackupManifestEntryPayload]
    public let totalBackedUpCount: Int
    public let lastRunTimestampMs: Int64?

    public init(entries: [BackupManifestEntryPayload], totalBackedUpCount: Int? = nil, lastRunTimestampMs: Int64? = nil) {
        self.entries = entries
        self.totalBackedUpCount = totalBackedUpCount ?? entries.count
        self.lastRunTimestampMs = lastRunTimestampMs
    }
}

public struct MirrorStartPayload: Codable, Equatable, Sendable {
    public let streamPort: Int
    public let maxWidth: Int
    public let maxHeight: Int
    public let fps: Int
    public let bitrateBps: Int
    public let includeAudio: Bool
    public let targetHost: String?

    public init(
        streamPort: Int = Int(DroidLinkPorts.mirrorStreamPort),
        maxWidth: Int = 1080,
        maxHeight: Int = 2400,
        fps: Int = 60,
        bitrateBps: Int = 8_000_000,
        includeAudio: Bool = false,
        targetHost: String? = nil
    ) {
        self.streamPort = streamPort
        self.maxWidth = maxWidth
        self.maxHeight = maxHeight
        self.fps = fps
        self.bitrateBps = bitrateBps
        self.includeAudio = includeAudio
        self.targetHost = targetHost
    }
}

public struct MirrorStopPayload: Codable, Equatable, Sendable {
    public let reason: String?

    public init(reason: String? = nil) {
        self.reason = reason
    }
}

public struct MirrorConfigPayload: Codable, Equatable, Sendable {
    public let bitrateBps: Int?
    public let fps: Int?
    public let requestKeyFrame: Bool
    public let includeAudio: Bool?
    public let scaleMode: String?
    public let rotationOverrideDeg: Int?

    public init(
        bitrateBps: Int? = nil,
        fps: Int? = nil,
        requestKeyFrame: Bool = false,
        includeAudio: Bool? = nil,
        scaleMode: String? = nil,
        rotationOverrideDeg: Int? = nil
    ) {
        self.bitrateBps = bitrateBps
        self.fps = fps
        self.requestKeyFrame = requestKeyFrame
        self.includeAudio = includeAudio
        self.scaleMode = scaleMode
        self.rotationOverrideDeg = rotationOverrideDeg
    }
}

public struct MirrorStatusPayload: Codable, Equatable, Sendable {
    public let active: Bool
    public let width: Int
    public let height: Int
    public let rotationDegrees: Int
    public let fps: Double
    public let accessibilityReady: Bool
    public let encryptedTls: Bool
    public let message: String?
    public let audioActive: Bool
    public let targetFps: Int
    public let bitrateBps: Int

    public init(
        active: Bool,
        width: Int = 0,
        height: Int = 0,
        rotationDegrees: Int = 0,
        fps: Double = 0,
        accessibilityReady: Bool = false,
        encryptedTls: Bool = true,
        message: String? = nil,
        audioActive: Bool = false,
        targetFps: Int = 60,
        bitrateBps: Int = 8_000_000
    ) {
        self.active = active
        self.width = width
        self.height = height
        self.rotationDegrees = rotationDegrees
        self.fps = fps
        self.accessibilityReady = accessibilityReady
        self.encryptedTls = encryptedTls
        self.message = message
        self.audioActive = audioActive
        self.targetFps = targetFps
        self.bitrateBps = bitrateBps
    }
}

public struct MirrorInputPayload: Codable, Equatable, Sendable {
    public let action: String
    public let normX: Double
    public let normY: Double
    public let endNormX: Double?
    public let endNormY: Double?
    public let deltaX: Double
    public let deltaY: Double
    public let durationMs: Int64
    public let text: String?
    public let globalAction: String?

    public init(
        action: String,
        normX: Double = 0,
        normY: Double = 0,
        endNormX: Double? = nil,
        endNormY: Double? = nil,
        deltaX: Double = 0,
        deltaY: Double = 0,
        durationMs: Int64 = 80,
        text: String? = nil,
        globalAction: String? = nil
    ) {
        self.action = action
        self.normX = normX
        self.normY = normY
        self.endNormX = endNormX
        self.endNormY = endNormY
        self.deltaX = deltaX
        self.deltaY = deltaY
        self.durationMs = durationMs
        self.text = text
        self.globalAction = globalAction
    }
}

public struct MirrorFileDropPayload: Codable, Equatable, Sendable {
    public let fileNames: [String]
    public let totalBytes: Int64
    public let normX: Double
    public let normY: Double

    public init(fileNames: [String], totalBytes: Int64 = 0, normX: Double = 0.5, normY: Double = 0.5) {
        self.fileNames = fileNames
        self.totalBytes = totalBytes
        self.normX = normX
        self.normY = normY
    }
}

public struct NetworkEndpointDescriptor: Codable, Equatable, Sendable {
    public let mode: String
    public let host: String
    public let port: Int
    public let priority: Int
    public let interfaceName: String?

    public init(
        mode: String,
        host: String,
        port: Int = Int(DroidLinkPorts.wsPort),
        priority: Int = 100,
        interfaceName: String? = nil
    ) {
        self.mode = mode
        self.host = host
        self.port = port
        self.priority = priority
        self.interfaceName = interfaceName
    }
}

public struct NetworkEndpointsPayload: Codable, Equatable, Sendable {
    public let endpoints: [NetworkEndpointDescriptor]
    public let activeMode: String
    public let stunReflexiveIp: String?
    public let stunReflexivePort: Int?

    public init(
        endpoints: [NetworkEndpointDescriptor],
        activeMode: String,
        stunReflexiveIp: String? = nil,
        stunReflexivePort: Int? = nil
    ) {
        self.endpoints = endpoints
        self.activeMode = activeMode
        self.stunReflexiveIp = stunReflexiveIp
        self.stunReflexivePort = stunReflexivePort
    }
}

public struct P2pIceSignalPayload: Codable, Equatable, Sendable {
    public let sessionId: String
    public let kind: String
    public let candidateIp: String?
    public let candidatePort: Int?
    public let ufrag: String?
    public let keyMaterialB64: String?

    public init(
        sessionId: String,
        kind: String,
        candidateIp: String? = nil,
        candidatePort: Int? = nil,
        ufrag: String? = nil,
        keyMaterialB64: String? = nil
    ) {
        self.sessionId = sessionId
        self.kind = kind
        self.candidateIp = candidateIp
        self.candidatePort = candidatePort
        self.ufrag = ufrag
        self.keyMaterialB64 = keyMaterialB64
    }
}

public struct HandoffActivityPayload: Codable, Equatable, Sendable {
    public let activityId: String
    public let kind: String
    public let title: String
    public let url: String?
    public let textSnippet: String?
    public let sourceDeviceName: String
    public let sourcePlatform: String
    public let expiresAtMs: Int64

    public init(
        activityId: String = UUID().uuidString,
        kind: String = "browser_url",
        title: String,
        url: String? = nil,
        textSnippet: String? = nil,
        sourceDeviceName: String = "Mac",
        sourcePlatform: String = "macos",
        expiresAtMs: Int64 = Int64((Date().timeIntervalSince1970 + 300) * 1000)
    ) {
        self.activityId = activityId
        self.kind = kind
        self.title = title
        self.url = url
        self.textSnippet = textSnippet
        self.sourceDeviceName = sourceDeviceName
        self.sourcePlatform = sourcePlatform
        self.expiresAtMs = expiresAtMs
    }
}

public struct HandoffResumePayload: Codable, Equatable, Sendable {
    public let activityId: String
    public let accepted: Bool
    public let targetPlatform: String

    public init(activityId: String, accepted: Bool = true, targetPlatform: String = "macos") {
        self.activityId = activityId
        self.accepted = accepted
        self.targetPlatform = targetPlatform
    }
}

public struct MacActionExecPayload: Codable, Equatable, Sendable {
    public let actionId: String
    public let actionKind: String
    public let argument: String?

    public init(actionId: String = UUID().uuidString, actionKind: String, argument: String? = nil) {
        self.actionId = actionId
        self.actionKind = actionKind
        self.argument = argument
    }
}

public struct MacActionResultPayload: Codable, Equatable, Sendable {
    public let actionId: String
    public let actionKind: String
    public let success: Bool
    public let message: String
    public let caffeineActive: Bool?
    public let muted: Bool?
    public let darkModeEnabled: Bool?

    public init(
        actionId: String,
        actionKind: String,
        success: Bool,
        message: String,
        caffeineActive: Bool? = nil,
        muted: Bool? = nil,
        darkModeEnabled: Bool? = nil
    ) {
        self.actionId = actionId
        self.actionKind = actionKind
        self.success = success
        self.message = message
        self.caffeineActive = caffeineActive
        self.muted = muted
        self.darkModeEnabled = darkModeEnabled
    }
}

public struct OtpCodeBridgePayload: Codable, Equatable, Sendable {
    public let otpId: String
    public let code: String
    public let sender: String
    public let appName: String
    public let receivedAtMs: Int64
    public let expiresAtMs: Int64

    public init(
        otpId: String = UUID().uuidString,
        code: String,
        sender: String,
        appName: String = "Messages",
        receivedAtMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
        expiresAtMs: Int64 = Int64((Date().timeIntervalSince1970 + 90) * 1000)
    ) {
        self.otpId = otpId
        self.code = code
        self.sender = sender
        self.appName = appName
        self.receivedAtMs = receivedAtMs
        self.expiresAtMs = expiresAtMs
    }
}

public struct FocusTimerSyncPayload: Codable, Equatable, Sendable {
    public let sessionId: String
    public let label: String
    public let phase: String
    public let durationSeconds: Int
    public let remainingSeconds: Int
    public let isRunning: Bool
    public let updatedAtMs: Int64
    public let autoDndEnabled: Bool

    public init(
        sessionId: String = UUID().uuidString,
        label: String = "Deep Focus",
        phase: String = "focus",
        durationSeconds: Int = 1500,
        remainingSeconds: Int = 1500,
        isRunning: Bool = false,
        updatedAtMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
        autoDndEnabled: Bool = true
    ) {
        self.sessionId = sessionId
        self.label = label
        self.phase = phase
        self.durationSeconds = durationSeconds
        self.remainingSeconds = remainingSeconds
        self.isRunning = isRunning
        self.updatedAtMs = updatedAtMs
        self.autoDndEnabled = autoDndEnabled
    }
}

public struct ErrorPayload: Codable, Sendable {
    public let code: String
    public let message: String
    public let relatedMessageId: String?

    public init(code: String, message: String, relatedMessageId: String? = nil) {
        self.code = code
        self.message = message
        self.relatedMessageId = relatedMessageId
    }
}

// MARK: - Transport Routing Contract

public protocol DroidLinkTransportRouter: AnyObject, Sendable {
    var localDeviceId: String { get }
    func send<P: Codable & Sendable>(
        type: MessageType,
        payload: P,
        toDeviceId targetDeviceId: String?
    ) async throws
}

public protocol DroidLinkFeatureModule: AnyObject {
    var handledTypes: Set<MessageType> { get }
    func handle(envelope: RawWireEnvelope) async
}
