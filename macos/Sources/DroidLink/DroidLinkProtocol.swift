import CryptoKit
import Foundation

/// Canonical DroidLink Continuity Wire Protocol models, shared byte-for-byte with Android.
public enum DroidLinkProtocol {
    public static let version = 2
    public static let maxSupportedVersion = 2
    public static let minCompatibleVersion = 1
    public static let bonjourServiceType = "_droidlink._tcp"
    public static let defaultControlPort: UInt16 = 47921
    public static let defaultTransferPort: UInt16 = 47922
    public static let udpBeaconPort: UInt16 = 47923
    public static let virtualWebcamPort: UInt16 = 47924
    public static let mirrorStreamPort: UInt16 = 47925
    public static let usbForwardedControlPort: Int = 47931
    public static let usbForwardedTransferPort: Int = 47932

    public static let maxControlFrameBytes = 2 * 1024 * 1024
    public static let maxTransferHeaderBytes = 64 * 1024
    public static let maxClipboardImageBytes = 1_572_864
    public static let maxFilesPerOffer = 1000
    public static let fileChunkSize = 256 * 1024

    public enum Capability {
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
        public static let chunkedTransferParallel = parallelChunkedTransferV2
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
        public static let proMirror120FpsV3 = "pro_mirror_120fps_v3"
        public static let multiNetwork4ModeV3 = "multi_network_4mode_v3"

        public static let defaultV2: [String] = [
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
            proMirror120FpsV3, multiNetwork4ModeV3
        ]

        public static let defaultMacCapabilities: [String] = defaultV2
    }

    public enum BinaryStatus: UInt8 {
        case rejected = 0
        case ready = 1
        case verifiedOK = 2
        case hashMismatch = 3
        case resumeOffset = 4
    }

    public enum MessageType: String, Codable {
        case hello
        case helloAck = "hello_ack"
        case helloUntrusted = "hello_untrusted"
        case pairRequest = "pair_request"
        case pairResponse = "pair_response"
        case pairRevoke = "pair_revoke"
        case ping
        case pong
        case batteryStatus = "battery_status"
        case clipboardUpdate = "clipboard_update"
        case notificationPost = "notification_post"
        case notificationDismiss = "notification_dismiss"
        case notificationReply = "notification_reply"
        case callEvent = "call_event"
        case callAction = "call_action"
        case smsEvent = "sms_event"
        case smsReply = "sms_reply"
        case transferOffer = "transfer_offer"
        case transferAccept = "transfer_accept"
        case transferReject = "transfer_reject"
        case transferCancel = "transfer_cancel"
        case transferProgress = "transfer_progress"
        case transferComplete = "transfer_complete"
        case urlShare = "url_share"
        case textShare = "text_share"
        case proximityHandoffIntent = "proximity_handoff_intent"
        case proximityHandoffConfirm = "proximity_handoff_confirm"
        case proximityHandoffCancel = "proximity_handoff_cancel"
        case chunkedTransferOffer = "chunked_transfer_offer"
        case chunkedTransferAccept = "chunked_transfer_accept"
        case chunkedTransferPause = "chunked_transfer_pause"
        case chunkedTransferResume = "chunked_transfer_resume"
        case chunkedTransferChunkAck = "chunked_transfer_chunk_ack"
        case chunkedTransferComplete = "chunked_transfer_complete"
        case avStreamTelemetry = "av_stream_telemetry"
        case hostProfileSync = "host_profile_sync"
    }

    /// Deterministic 6-digit Short Authentication String (SAS) derived from both peers' X.509 SHA-256 fingerprints.
    public static func sasCode(fingerprintA: String, fingerprintB: String) -> String {
        let a = fingerprintA.uppercased()
        let b = fingerprintB.uppercased()
        let ordered = a < b ? "\(a):\(b)" : "\(b):\(a)"
        let digest = SHA256.hash(data: Data(ordered.utf8))
        let bytes = Array(digest)
        let b0 = UInt32(bytes[0]) << 24
        let b1 = UInt32(bytes[1]) << 16
        let b2 = UInt32(bytes[2]) << 8
        let b3 = UInt32(bytes[3])
        let num = (b0 | b1 | b2 | b3) % 1_000_000
        return String(format: "%06u", num)
    }

    /// Computes HMAC-SHA256 proof over `clientFp:serverFp` using a one-time QR pairing token.
    public static func qrPairingProof(token: String, clientFingerprint: String, serverFingerprint: String) -> String {
        let key = SymmetricKey(data: Data(token.utf8))
        let message = "\(clientFingerprint.uppercased()):\(serverFingerprint.uppercased())"
        let mac = HMAC<SHA256>.authenticationCode(for: Data(message.utf8), using: key)
        return mac.map { String(format: "%02X", $0) }.joined()
    }
}

/// Generic JSON envelope for WebSocket messages.
struct DroidLinkEnvelope<Payload: Codable>: Codable {
    var v: Int = DroidLinkProtocol.version
    var id: String = UUID().uuidString
    var type: DroidLinkProtocol.MessageType
    var ts: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    var deviceId: String
    var payload: Payload
}

/// Header-only decoder for inspecting `type` and `deviceId` before decoding the typed payload.
struct DroidLinkEnvelopeHeader: Codable {
    let v: Int
    let id: String
    let type: String
    let ts: Int64
    let deviceId: String
}

// MARK: - Payloads

struct HelloPayload: Codable, Equatable {
    var deviceName: String
    var platform: String        // "macos" or "android"
    var model: String
    var osVersion: String
    var controlPort: Int
    var transferPort: Int
    var certFingerprint: String // 64-char uppercase SHA-256 hex
    var capabilities: [String]
    var protocolVersion: Int? = DroidLinkProtocol.version
}

public struct NegotiatedSessionCapabilities: Equatable, Sendable {
    public static let v1Fallback = NegotiatedSessionCapabilities(negotiatedVersion: 1, activeCapabilities: [])

    public let negotiatedVersion: Int
    public let activeCapabilities: Set<String>

    public var protocolVersion: Int { negotiatedVersion }
    public var capabilities: Set<String> { activeCapabilities }

    public init(negotiatedVersion: Int, activeCapabilities: Set<String>) {
        self.negotiatedVersion = negotiatedVersion
        self.activeCapabilities = activeCapabilities
    }

    public func supports(_ capability: String) -> Bool {
        activeCapabilities.contains(capability)
    }

    public var isV2: Bool { negotiatedVersion >= 2 }
}

public enum ProtocolNegotiator {
    public static func negotiate(
        localVersion: Int = DroidLinkProtocol.maxSupportedVersion,
        peerVersion: Int?,
        localCapabilities: [String] = DroidLinkProtocol.Capability.defaultV2,
        peerCapabilities: [String]?
    ) -> NegotiatedSessionCapabilities {
        let effectivePeer = max(DroidLinkProtocol.minCompatibleVersion, peerVersion ?? 1)
        let version = min(localVersion, effectivePeer)
        let shared = Set(localCapabilities).intersection(Set(peerCapabilities ?? []))
        let filtered: Set<String> = version < 2 ? shared.filter { !$0.hasSuffix("_v2") } : shared
        return NegotiatedSessionCapabilities(negotiatedVersion: version, activeCapabilities: filtered)
    }

    public static func negotiate(
        localVersion: Int = DroidLinkProtocol.maxSupportedVersion,
        localCapabilities: [String] = DroidLinkProtocol.Capability.defaultV2,
        remoteVersion: Int?,
        remoteCapabilities: [String]?
    ) -> NegotiatedSessionCapabilities {
        negotiate(
            localVersion: localVersion,
            peerVersion: remoteVersion,
            localCapabilities: localCapabilities,
            peerCapabilities: remoteCapabilities
        )
    }
}

struct V1PairRequestPayload: Codable, Equatable {
    var deviceName: String
    var model: String
    var platform: String
    var certFingerprint: String
    var qrProof: String?        // HMAC-SHA256 if scanned from QR code
    var transferPort: Int
}

struct V1PairResponsePayload: Codable, Equatable {
    var accepted: Bool
    var deviceName: String
    var model: String
    var certFingerprint: String
    var reason: String?
    var transferPort: Int
}

struct EmptyPayload: Codable, Equatable {
    init() {}
}

struct PingPongPayload: Codable, Equatable {
    var sentAtMs: Int64
}

struct V1BatteryStatusPayload: Codable, Equatable {
    var percent: Int
    var isCharging: Bool
    var isFull: Bool
    var temperatureC: Double?
    var lowBatteryWarning: Bool
}

struct ClipboardUpdatePayload: Codable, Equatable {
    var clipId: String
    var mimeType: String        // "text/plain" or "image/png"
    var contentHash: String     // 64-char SHA-256 hex for loop prevention
    var textContent: String?
    var imageBase64: String?
    var cipherBox: String? = nil
}

struct V1NotificationPostPayload: Codable, Equatable, Identifiable {
    var notifKey: String
    var packageName: String
    var appName: String
    var title: String
    var body: String
    var timestampMs: Int64
    var canReply: Bool
    var actions: [String]
    var category: String?

    var id: String { notifKey }
}

struct V1NotificationDismissPayload: Codable, Equatable {
    var notifKey: String
}

struct V1NotificationReplyPayload: Codable, Equatable {
    var notifKey: String
    var replyText: String
}

struct CallEventPayload: Codable, Equatable, Identifiable {
    enum State: String, Codable {
        case ringing, ongoing, missed, ended
    }
    var callId: String
    var state: State
    var phoneNumber: String
    var callerName: String?
    var timestampMs: Int64
    var canAnswer: Bool
    var canReject: Bool

    var id: String { callId }
}

struct CallActionPayload: Codable, Equatable {
    enum Action: String, Codable {
        case answer, reject
    }
    var callId: String
    var action: Action
}

struct SmsEventPayload: Codable, Equatable, Identifiable {
    var messageId: String
    var senderNumber: String
    var senderName: String?
    var body: String
    var timestampMs: Int64
    var notifKey: String?

    var id: String { messageId }
}

struct SmsReplyPayload: Codable, Equatable {
    var messageId: String
    var recipientNumber: String
    var body: String
    var notifKey: String?
}

struct TransferFileDescriptor: Codable, Equatable, Identifiable {
    var fileId: String
    var name: String
    var size: Int64
    var mimeType: String
    var sha256: String
    var relativePath: String? = nil
    var previewBase64: String? = nil

    var id: String { fileId }
}

struct TransferOfferPayload: Codable, Equatable {
    var sessionId: String
    var sessionSecret: String
    var senderName: String
    var files: [TransferFileDescriptor]
    var totalBytes: Int64
    var transferPort: Int
}

struct TransferDecisionPayload: Codable, Equatable {
    var sessionId: String
    var accepted: Bool
    var reason: String?
    var transferPort: Int
}

struct TransferCancelPayload: Codable, Equatable {
    var sessionId: String
    var reason: String?
}

struct TransferProgressPayload: Codable, Equatable {
    var sessionId: String
    var bytesTransferred: Int64
    var totalBytes: Int64
}

struct TransferCompletePayload: Codable, Equatable {
    var sessionId: String
    var verifiedCount: Int
}

struct BinaryStreamHeader: Codable, Equatable {
    var sessionId: String
    var sessionSecret: String
    var fileId: String
    var name: String
    var size: Int64
    var sha256: String
    var offset: Int64
    var relativePath: String? = nil
}

/// Lightweight UDP Subnet Discovery Beacon (`255.255.255.255:47923`) for Zero-QR 1-Tap Nearby Pairing.
struct DroidLinkUDPBeacon: Codable, Equatable {
    var t: String = "dl_beacon"
    var v: Int = DroidLinkProtocol.version
    var id: String
    var name: String
    var plat: String
    var model: String
    var ip: String
    var ws: Int
    var xfer: Int
    var fp: String
    var band: String? = nil
}

struct UrlSharePayload: Codable, Equatable {
    var url: String
    var title: String?
}

struct TextSharePayload: Codable, Equatable {
    var text: String
    var title: String?
}

/// Ultra-compact QR Pairing URI (`droidlink://pair?d=...&n=...&i=...&f=...&t=...`) with backward-compatible v1 parser.
struct DroidLinkPairingURI: Equatable {
    var deviceId: String
    var deviceName: String
    var ip: String
    var controlPort: Int
    var transferPort: Int
    var certFingerprint: String // 16..64 uppercase SHA-256 hex prefix
    var token: String

    /// Compact QR payload (~85 chars) for low-density, large-module instant camera lock.
    var uriString: String {
        var comps = URLComponents()
        comps.scheme = "droidlink"
        comps.host = "pair"
        var items: [URLQueryItem] = [
            URLQueryItem(name: "d", value: deviceId),
            URLQueryItem(name: "n", value: deviceName),
            URLQueryItem(name: "i", value: ip),
        ]
        if controlPort != Int(DroidLinkProtocol.defaultControlPort) {
            items.append(URLQueryItem(name: "p", value: String(controlPort)))
        }
        if transferPort != Int(DroidLinkProtocol.defaultTransferPort) {
            items.append(URLQueryItem(name: "x", value: String(transferPort)))
        }
        items.append(URLQueryItem(name: "f", value: certFingerprint.uppercased()))
        items.append(URLQueryItem(name: "t", value: token))
        comps.queryItems = items
        return comps.string ?? ""
    }

    static func parse(_ raw: String) -> DroidLinkPairingURI? {
        guard let comps = URLComponents(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = comps.scheme?.lowercased(),
              (scheme == "droidlink" || scheme == "macconnect"),
              comps.host?.lowercased() == "pair",
              let items = comps.queryItems else { return nil }
        func val(_ keys: String...) -> String? {
            for k in keys {
                if let found = items.first(where: { $0.name == k })?.value, !found.isEmpty {
                    return found
                }
            }
            return nil
        }

        let portStr = val("p", "port") ?? String(DroidLinkProtocol.defaultControlPort)
        let xferStr = val("x", "xfer") ?? String(DroidLinkProtocol.defaultTransferPort)

        guard let id = val("d", "id"), Validation.isSafeIdentifier(id),
              let name = val("n", "name"), !name.isEmpty,
              let ip = val("i", "ip"), Validation.isPrivateLANIPv4(ip),
              let port = Int(portStr), Validation.isValidPort(port),
              let xfer = Int(xferStr), Validation.isValidPort(xfer),
              let fp = val("f", "fp")?.uppercased(), Validation.isValidSHA256PrefixHex(fp),
              let token = val("t", "token"), Validation.isSafePairingSecret(token) else { return nil }

        return DroidLinkPairingURI(deviceId: id,
                                   deviceName: QuickShareInbound.cleanLabel(name, fallback: "Mac"),
                                   ip: ip,
                                   controlPort: port,
                                   transferPort: xfer,
                                   certFingerprint: fp,
                                   token: token)
    }
}
