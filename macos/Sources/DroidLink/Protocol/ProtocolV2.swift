import Foundation

public enum DroidLinkPorts {
    public static let protocolVersion: Int = 2
    public static let wsPort: UInt16 = 47921
    public static let filePort: UInt16 = 47922
    public static let discoveryUdpPort: UInt16 = 47923
    public static let usbWsPort: UInt16 = 47931
    public static let usbFilePort: UInt16 = 47932
    public static let trackpadUdpPort: UInt16 = 47928
    public static let reverseAudioPort: UInt16 = 47929
    public static let mdnsServiceType: String = "_droidlink._tcp"
}

public enum MessageType: String, Codable, CaseIterable, Sendable {
    // Pairing & Session
    case pairRequest = "pair_request"
    case pairResponse = "pair_response"
    case pairConfirm = "pair_confirm"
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

    // Parallel Multi-Stream Chunked Transfer
    case chunkedTransferOffer = "chunked_transfer_offer"
    case chunkedTransferAccept = "chunked_transfer_accept"
    case chunkedTransferResumeQuery = "chunked_transfer_resume_query"
    case chunkedTransferResumeBitmap = "chunked_transfer_resume_bitmap"
    case chunkedTransferChunkAck = "chunked_transfer_chunk_ack"
    case chunkedTransferPause = "chunked_transfer_pause"
    case chunkedTransferComplete = "chunked_transfer_complete"

    // Multi-Host Pairing
    case hostProfileSync = "host_profile_sync"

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

// MARK: - Envelopes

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
}

// MARK: - Compact QR Payload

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

public struct AuthHelloPayload: Codable, Sendable {
    public let protocolVersion: Int
    public let deviceId: String
    public let deviceName: String
    public let deviceModel: String
    public let platform: String
    public let osVersion: String
    public let appVersion: String
    public let certFingerprint: String
    public let capabilities: [String]

    public init(
        protocolVersion: Int = DroidLinkPorts.protocolVersion,
        deviceId: String,
        deviceName: String,
        deviceModel: String,
        platform: String,
        osVersion: String,
        appVersion: String,
        certFingerprint: String,
        capabilities: [String]
    ) {
        self.protocolVersion = protocolVersion
        self.deviceId = deviceId
        self.deviceName = deviceName
        self.deviceModel = deviceModel
        self.platform = platform
        self.osVersion = osVersion
        self.appVersion = appVersion
        self.certFingerprint = certFingerprint
        self.capabilities = capabilities
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.protocolVersion = try c.decodeIfPresent(Int.self, forKey: .protocolVersion) ?? 1
        self.deviceId = try c.decode(String.self, forKey: .deviceId)
        self.deviceName = try c.decode(String.self, forKey: .deviceName)
        self.deviceModel = try c.decode(String.self, forKey: .deviceModel)
        self.platform = try c.decode(String.self, forKey: .platform)
        self.osVersion = try c.decode(String.self, forKey: .osVersion)
        self.appVersion = try c.decode(String.self, forKey: .appVersion)
        self.certFingerprint = try c.decode(String.self, forKey: .certFingerprint)
        self.capabilities = try c.decodeIfPresent([String].self, forKey: .capabilities) ?? []
    }
}

public struct AuthAckPayload: Codable, Sendable {
    public let protocolVersion: Int
    public let authenticated: Bool
    public let deviceId: String
    public let deviceName: String
    public let reason: String?
    public let requiresRepair: Bool
    public let negotiatedCapabilities: [String]

    public init(
        protocolVersion: Int = DroidLinkPorts.protocolVersion,
        authenticated: Bool,
        deviceId: String,
        deviceName: String,
        reason: String? = nil,
        requiresRepair: Bool = false,
        negotiatedCapabilities: [String] = []
    ) {
        self.protocolVersion = protocolVersion
        self.authenticated = authenticated
        self.deviceId = deviceId
        self.deviceName = deviceName
        self.reason = reason
        self.requiresRepair = requiresRepair
        self.negotiatedCapabilities = negotiatedCapabilities
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.protocolVersion = try c.decodeIfPresent(Int.self, forKey: .protocolVersion) ?? 1
        self.authenticated = try c.decode(Bool.self, forKey: .authenticated)
        self.deviceId = try c.decode(String.self, forKey: .deviceId)
        self.deviceName = try c.decode(String.self, forKey: .deviceName)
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
}

public struct SmsThreadsResponsePayload: Codable, Sendable {
    public let threads: [SmsThreadItem]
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
}

public struct SmsMessagesResponsePayload: Codable, Sendable {
    public let threadId: String
    public let messages: [SmsMessageItem]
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
}

public struct MediaCommandPayload: Codable, Sendable {
    public let command: String
    public let value: Int64?
}

public struct PresentationCommandPayload: Codable, Sendable {
    public let action: String
    public let normX: Double?
    public let normY: Double?
}

public struct PresentationStatePayload: Codable, Sendable {
    public let active: Bool
    public let appName: String
    public let slideIndex: Int?
    public let totalSlides: Int?
    public let speakerNotes: String?
}

public struct FindPhoneRingPayload: Codable, Sendable {
    public let durationSeconds: Int
    public let maxVolume: Bool
    public let flashTorch: Bool
    public let message: String?
}

public struct FindPhoneStopPayload: Codable, Sendable {
    public let reason: String?
}

public struct FindPhoneAckPayload: Codable, Sendable {
    public let ringing: Bool
    public let batteryLevel: Int?
}

public struct ClipboardPushPayload: Codable, Equatable, Identifiable, Sendable {
    public var id: String { entryId }
    public let entryId: String
    public let mimeType: String
    public let text: String?
    public let imageBase64: String?
    public let timestamp: Int64
    public let sourceApp: String?
}

public struct ClipboardSyncRequestPayload: Codable, Sendable {
    public let limit: Int
}

public struct ClipboardHistoryResponsePayload: Codable, Sendable {
    public let entries: [ClipboardPushPayload]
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
}

public struct FileAcceptPayload: Codable, Sendable {
    public let transferId: String
    public let resumeOffset: Int64
}

public struct FileRejectPayload: Codable, Sendable {
    public let transferId: String
    public let reason: String
}

public struct FileProgressPayload: Codable, Sendable {
    public let transferId: String
    public let bytesTransferred: Int64
    public let totalBytes: Int64
}

public struct FileCompletePayload: Codable, Sendable {
    public let transferId: String
    public let success: Bool
    public let savedPath: String?
    public let sha256: String?
    public let errorMessage: String?
}

public struct FolderSyncFileEntry: Codable, Equatable, Sendable {
    public let relativePath: String
    public let sizeBytes: Int64
    public let modifiedMs: Int64
    public let sha256: String
    public let deleted: Bool
}

public struct FolderSyncManifestPayload: Codable, Sendable {
    public let syncRootId: String
    public let rootName: String
    public let files: [FolderSyncFileEntry]
}

public struct FolderSyncDiffPayload: Codable, Sendable {
    public let syncRootId: String
    public let requestedPaths: [String]
    public let deletePaths: [String]
}

public struct PhotoBackupStatusPayload: Codable, Sendable {
    public let enabled: Bool
    public let pendingCount: Int
    public let backedUpCount: Int
    public let lastBackupTimestamp: Int64?
    public let wifiOnly: Bool
}

public struct PhotoBackupRequestPayload: Codable, Sendable {
    public let sinceTimestamp: Int64?
    public let maxItems: Int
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
}

public struct PhotoBackupAckPayload: Codable, Sendable {
    public let mediaId: String
    public let transferId: String
    public let alreadyExists: Bool
    public let accepted: Bool
}

public struct OpenLinkPayload: Codable, Sendable {
    public let url: String
    public let title: String?
    public let openInBackground: Bool
}

public struct BatteryStatusPayload: Codable, Equatable, Sendable {
    public let levelPercent: Int
    public let isCharging: Bool
    public let isPowerSave: Bool
    public let temperatureC: Double?
    public let estimatedMinutesRemaining: Int?
}

public struct DndStatePayload: Codable, Equatable, Sendable {
    public let enabled: Bool
    public let mode: String
    public let untilTimestamp: Int64?
}

public struct DndSetPayload: Codable, Sendable {
    public let enabled: Bool
    public let mode: String
    public let durationMinutes: Int?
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
        framingVersion: Int = 2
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
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.sessionId = try c.decode(String.self, forKey: .sessionId)
        self.video = try c.decode(Bool.self, forKey: .video)
        self.audio = try c.decode(Bool.self, forKey: .audio)
        self.cameraFacing = try c.decode(String.self, forKey: .cameraFacing)
        self.width = try c.decode(Int.self, forKey: .width)
        self.height = try c.decode(Int.self, forKey: .height)
        self.fps = try c.decode(Int.self, forKey: .fps)
        self.bitrateKbps = try c.decode(Int.self, forKey: .bitrateKbps)
        self.pixelFormat = try c.decodeIfPresent(String.self, forKey: .pixelFormat) ?? "h264"
        self.orientationDegrees = try c.decodeIfPresent(Int.self, forKey: .orientationDegrees) ?? 0
        self.framingVersion = try c.decodeIfPresent(Int.self, forKey: .framingVersion) ?? 1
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
}

public struct AvStreamConfigPayload: Codable, Sendable {
    public let sessionId: String
    public let cameraFacing: String?
    public let torchEnabled: Bool?
    public let zoomRatio: Double?
    public let micMuted: Bool?
    public let resolutionPreset: String?
    public let orientationDegrees: Int?

    public init(
        sessionId: String,
        cameraFacing: String? = nil,
        torchEnabled: Bool? = nil,
        zoomRatio: Double? = nil,
        micMuted: Bool? = nil,
        resolutionPreset: String? = nil,
        orientationDegrees: Int? = nil
    ) {
        self.sessionId = sessionId
        self.cameraFacing = cameraFacing
        self.torchEnabled = torchEnabled
        self.zoomRatio = zoomRatio
        self.micMuted = micMuted
        self.resolutionPreset = resolutionPreset
        self.orientationDegrees = orientationDegrees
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
}

public struct ProximityHandoffConfirmPayload: Codable, Sendable {
    public let handoffId: String
    public let accepted: Bool
    public let transferSessionId: String?

    public init(handoffId: String, accepted: Bool, transferSessionId: String? = nil) {
        self.handoffId = handoffId
        self.accepted = accepted
        self.transferSessionId = transferSessionId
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
        relativePath: String? = nil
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
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.transferId = try c.decode(String.self, forKey: .transferId)
        self.fileName = try c.decode(String.self, forKey: .fileName)
        self.mimeType = try c.decode(String.self, forKey: .mimeType)
        self.totalBytes = try c.decode(Int64.self, forKey: .totalBytes)
        self.chunkSizeBytes = try c.decode(Int.self, forKey: .chunkSizeBytes)
        self.totalChunks = try c.decode(Int.self, forKey: .totalChunks)
        self.parallelStreams = try c.decode(Int.self, forKey: .parallelStreams)
        self.fileSha256 = try c.decode(String.self, forKey: .fileSha256)
        self.dataPort = try c.decode(Int.self, forKey: .dataPort)
        self.senderName = try c.decode(String.self, forKey: .senderName)
        self.relativePath = try c.decodeIfPresent(String.self, forKey: .relativePath)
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

public struct HostProfileSyncPayload: Codable, Sendable {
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
    public let direction: String // "bidirectional", "phone_to_mac", "mac_to_phone", "off"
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

public struct ErrorPayload: Codable, Sendable {
    public let code: String
    public let message: String
    public let relatedMessageId: String?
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
