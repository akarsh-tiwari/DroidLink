// Built with DroidLink by Vaibhav Tripathi.

#if canImport(AppKit)
import AppKit
#endif
#if canImport(AVFoundation)
import AVFoundation
#endif
#if canImport(Contacts)
import Contacts
#endif
#if canImport(CoreAudio)
import CoreAudio
#endif
import DroidLinkCore
import Foundation
#if canImport(IOBluetooth)
import IOBluetooth
#endif

/// `[FEAT-3]` Supported voice routing modes for Active Call Audio.
public enum CallAudioRouteKind: String, CaseIterable, Identifiable, Codable, Sendable {
    case phoneEarpiece = "phone_earpiece"
    case bluetoothHfp = "bluetooth_hfp"
    case macMtlsFallback = "mac_mtls_audio"
    case speaker = "phone_speaker"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .phoneEarpiece: return "Phone"
        case .bluetoothHfp: return "Bluetooth HFP"
        case .macMtlsFallback: return "Mac Audio (mTLS)"
        case .speaker: return "Speaker"
        }
    }

    public var sfSymbol: String {
        switch self {
        case .phoneEarpiece: return "iphone"
        case .bluetoothHfp: return "wave.3.right"
        case .macMtlsFallback: return "macbook.and.iphone"
        case .speaker: return "speaker.wave.3.fill"
        }
    }

    public static func fromWire(_ raw: String) -> CallAudioRouteKind {
        switch raw.lowercased() {
        case "bluetooth_hfp", "hfp": return .bluetoothHfp
        case "mac_mtls_audio", "mac_mic", "mac_audio": return .macMtlsFallback
        case "phone_speaker", "speaker": return .speaker
        default: return .phoneEarpiece
        }
    }
}

public struct BluetoothHfpDeviceInfo: Identifiable, Equatable, Sendable {
    public var id: String { address }
    public let name: String
    public let address: String
    public let isConnected: Bool
    public let supportsHandsFree: Bool

    public init(name: String, address: String, isConnected: Bool, supportsHandsFree: Bool) {
        self.name = name
        self.address = address
        self.isConnected = isConnected
        self.supportsHandsFree = supportsHandsFree
    }
}

public enum CallVoiceCodecKind: UInt8, Equatable, Sendable {
    case pcm16 = 1
    case opus = 2
}

public struct CallVoiceFrame: Equatable, Sendable {
    public let codec: CallVoiceCodecKind
    public let sequenceNumber: UInt32
    public let sampleRateHz: UInt32
    public let payload: Data

    public init(codec: CallVoiceCodecKind, sequenceNumber: UInt32, sampleRateHz: UInt32 = 16_000, payload: Data) {
        self.codec = codec
        self.sequenceNumber = sequenceNumber
        self.sampleRateHz = sampleRateHz
        self.payload = payload
    }
}

/// Deterministic low-latency voice packet codec for mTLS call audio fallback (`DV` magic + 13-byte header).
public enum CallVoiceFrameCodec {
    public static let magic0: UInt8 = 0x44 // 'D'
    public static let magic1: UInt8 = 0x56 // 'V'
    public static let headerSize = 13

    public static func encode(_ frame: CallVoiceFrame) -> Data? {
        guard frame.payload.count <= Int(UInt16.max) else { return nil }
        var out = Data(capacity: headerSize + frame.payload.count)
        out.append(magic0)
        out.append(magic1)
        out.append(frame.codec.rawValue)
        var seqBE = frame.sequenceNumber.bigEndian
        withUnsafeBytes(of: &seqBE) { out.append(contentsOf: $0) }
        var rateBE = frame.sampleRateHz.bigEndian
        withUnsafeBytes(of: &rateBE) { out.append(contentsOf: $0) }
        var lenBE = UInt16(frame.payload.count).bigEndian
        withUnsafeBytes(of: &lenBE) { out.append(contentsOf: $0) }
        out.append(frame.payload)
        return out
    }

    public static func decode(_ data: Data) -> CallVoiceFrame? {
        guard data.count >= headerSize else { return nil }
        let base = data.startIndex
        guard data[base] == magic0, data[base + 1] == magic1,
              let codec = CallVoiceCodecKind(rawValue: data[base + 2]) else {
            return nil
        }
        let seq = (UInt32(data[base + 3]) << 24) |
                  (UInt32(data[base + 4]) << 16) |
                  (UInt32(data[base + 5]) << 8) |
                  UInt32(data[base + 6])
        let rate = (UInt32(data[base + 7]) << 24) |
                   (UInt32(data[base + 8]) << 16) |
                   (UInt32(data[base + 9]) << 8) |
                   UInt32(data[base + 10])
        let len = (UInt16(data[base + 11]) << 8) | UInt16(data[base + 12])
        guard data.count >= headerSize + Int(len) else { return nil }
        let payload = data.subdata(in: (base + headerSize)..<(base + headerSize + Int(len)))
        return CallVoiceFrame(codec: codec, sequenceNumber: seq, sampleRateHz: rate, payload: payload)
    }
}

public struct ContactAvatarInfo: Equatable, Sendable {
    public let displayName: String
    public let initials: String
    public let thumbnailData: Data?
    public let accentPaletteIndex: Int

    public init(displayName: String, initials: String, thumbnailData: Data?, accentPaletteIndex: Int) {
        self.displayName = displayName
        self.initials = initials
        self.thumbnailData = thumbnailData
        self.accentPaletteIndex = accentPaletteIndex
    }
}

/// Safe macOS Contacts avatar lookup with deterministic initials fallback (never prompts permission modals in headless CI).
public enum ContactAvatarResolver {
    public static func initials(for name: String?, phoneNumber: String) -> String {
        let trimmed = (name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            let parts = trimmed.split(whereSeparator: { $0.isWhitespace })
            if parts.count >= 2, let first = parts.first?.first, let last = parts.last?.first {
                return "\(first)\(last)".uppercased()
            }
            if let first = trimmed.first {
                return String(first).uppercased()
            }
        }
        let digits = phoneNumber.filter(\.isNumber)
        if let lastTwo = digits.suffix(2).nonEmptyString {
            return lastTwo
        }
        return "?"
    }

    public static func resolve(contactName: String?, phoneNumber: String) -> ContactAvatarInfo {
        let label = (contactName?.isEmpty == false ? contactName! : phoneNumber)
        let monogram = initials(for: contactName, phoneNumber: phoneNumber)
        let hash = abs(label.utf8.reduce(0) { ($0 &* 31) &+ Int($1) }) % 5

        var avatarData: Data?
        #if canImport(Contacts)
        if CNContactStore.authorizationStatus(for: .contacts) == .authorized {
            let store = CNContactStore()
            let keys: [CNKeyDescriptor] = [
                CNContactThumbnailImageDataKey as CNKeyDescriptor,
                CNContactGivenNameKey as CNKeyDescriptor,
                CNContactFamilyNameKey as CNKeyDescriptor
            ]
            if !phoneNumber.isEmpty {
                let predicate = CNContact.predicateForContacts(matching: CNPhoneNumber(stringValue: phoneNumber))
                if let match = try? store.unifiedContacts(matching: predicate, keysToFetch: keys).first {
                    avatarData = match.thumbnailImageData
                }
            }
            if avatarData == nil, let name = contactName, !name.isEmpty {
                let predicate = CNContact.predicateForContacts(matchingName: name)
                if let match = try? store.unifiedContacts(matching: predicate, keysToFetch: keys).first {
                    avatarData = match.thumbnailImageData
                }
            }
        }
        #endif

        return ContactAvatarInfo(
            displayName: label,
            initials: monogram,
            thumbnailData: avatarData,
            accentPaletteIndex: hash
        )
    }
}

private extension Substring {
    var nonEmptyString: String? {
        isEmpty ? nil : String(self)
    }
}

/// `[FEAT-3]` Coordinates Bluetooth HFP auto-connect, low-latency mTLS Opus/PCM call audio fallback,
/// DTMF keypad tones, contact avatar caching, and MMS thumbnail previews.
@MainActor
public final class CallAudioAndHfpHelper: ObservableObject, DroidLinkFeatureModule {
    @Published public private(set) var activeRoute: CallAudioRouteKind = .phoneEarpiece
    @Published public private(set) var hfpDevices: [BluetoothHfpDeviceInfo] = []
    @Published public private(set) var connectedHfpDeviceName: String?
    @Published public private(set) var isFallbackAudioActive: Bool = false
    @Published public private(set) var lastRouteStatusMessage: String?
    @Published public private(set) var sentDtmfDigits: String = ""

    public let handledTypes: Set<MessageType> = [
        .callAudioRoute
    ]

    private weak var router: DroidLinkTransportRouter?
    private var avatarCache: [String: ContactAvatarInfo] = [:]
    private let hfpScannerOverride: (() -> [BluetoothHfpDeviceInfo])?

    public init(
        router: DroidLinkTransportRouter? = nil,
        hfpScannerOverride: (() -> [BluetoothHfpDeviceInfo])? = nil
    ) {
        self.router = router
        self.hfpScannerOverride = hfpScannerOverride
    }

    public func attach(router: DroidLinkTransportRouter) {
        self.router = router
    }

    public func avatar(for contactName: String?, phoneNumber: String) -> ContactAvatarInfo {
        let key = "\(contactName ?? "")::\(phoneNumber)"
        if let cached = avatarCache[key] { return cached }
        let resolved = ContactAvatarResolver.resolve(contactName: contactName, phoneNumber: phoneNumber)
        avatarCache[key] = resolved
        return resolved
    }

    @discardableResult
    public func refreshBluetoothHfpDevices() -> [BluetoothHfpDeviceInfo] {
        if let override = hfpScannerOverride {
            let list = override()
            hfpDevices = list
            connectedHfpDeviceName = list.first(where: \.isConnected)?.name
            return list
        }
        #if canImport(IOBluetooth)
        let paired = (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice]) ?? []
        let mapped = paired.map { dev -> BluetoothHfpDeviceInfo in
            let name = dev.name ?? "Bluetooth Device"
            let addr = dev.addressString ?? UUID().uuidString
            let connected = dev.isConnected()
            // Hands-Free Profile / Headset Profile service record check (SDK-stable across macOS 14/15)
            let supportsHfp = (dev.services as? [IOBluetoothSDPServiceRecord])?.contains { record in
                let serviceName = (record.getServiceName() ?? "").lowercased()
                return serviceName.contains("handsfree")
                    || serviceName.contains("hands-free")
                    || serviceName.contains("headset")
                    || serviceName.contains("audio")
            } ?? true
            return BluetoothHfpDeviceInfo(
                name: name,
                address: addr,
                isConnected: connected,
                supportsHandsFree: supportsHfp
            )
        }
        hfpDevices = mapped
        connectedHfpDeviceName = mapped.first(where: { $0.isConnected && $0.supportsHandsFree })?.name
        return mapped
        #else
        hfpDevices = []
        connectedHfpDeviceName = nil
        return []
        #endif
    }

    /// Attempts Bluetooth HFP auto-connect to the paired phone; cleanly falls back to low-latency mTLS Opus/PCM audio routing if unavailable.
    @discardableResult
    public func autoConnectHfpOrFallback(
        callId: String,
        deviceId: String?,
        preferredPhoneName: String? = nil
    ) -> CallAudioRouteKind {
        let devices = refreshBluetoothHfpDevices()
        let matchedHfp = devices.first { dev in
            guard dev.supportsHandsFree else { return false }
            if let preferred = preferredPhoneName, !preferred.isEmpty {
                return dev.name.localizedCaseInsensitiveContains(preferred) && dev.isConnected
            }
            return dev.isConnected
        }

        if let matchedHfp {
            selectAudioRoute(.bluetoothHfp, callId: callId, deviceId: deviceId)
            connectedHfpDeviceName = matchedHfp.name
            lastRouteStatusMessage = "Routed via Bluetooth HFP (\(matchedHfp.name))"
            return .bluetoothHfp
        }

        #if canImport(IOBluetooth)
        if hfpScannerOverride == nil, let preferred = preferredPhoneName, !preferred.isEmpty {
            let paired = (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice]) ?? []
            if let phone = paired.first(where: { ($0.name ?? "").localizedCaseInsensitiveContains(preferred) }) {
                if phone.openConnection() == kIOReturnSuccess {
                    selectAudioRoute(.bluetoothHfp, callId: callId, deviceId: deviceId)
                    connectedHfpDeviceName = phone.name
                    lastRouteStatusMessage = "Connected Bluetooth HFP (\(phone.name ?? preferred))"
                    return .bluetoothHfp
                }
            }
        }
        #endif

        selectAudioRoute(.macMtlsFallback, callId: callId, deviceId: deviceId)
        lastRouteStatusMessage = "Bluetooth HFP unavailable — active mTLS Opus/PCM call bridge"
        return .macMtlsFallback
    }

    public func selectAudioRoute(
        _ route: CallAudioRouteKind,
        callId: String,
        deviceId: String?,
        sampleRateHz: Int = 16_000
    ) {
        activeRoute = route
        isFallbackAudioActive = (route == .macMtlsFallback)
        if route == .phoneEarpiece {
            lastRouteStatusMessage = "Audio on phone earpiece"
        } else if route == .speaker {
            lastRouteStatusMessage = "Audio on phone speaker"
        } else if route == .macMtlsFallback {
            lastRouteStatusMessage = "Low-latency mTLS Opus/PCM audio route requested"
        }

        let payload = CallAudioRoutePayload(
            callId: callId,
            route: route.rawValue,
            hostAudioPort: route == .macMtlsFallback ? Int(DroidLinkPorts.reverseAudioPort) : nil,
            sampleRateHz: sampleRateHz,
            isActive: route != .phoneEarpiece
        )
        Task {
            try? await router?.send(type: .callAudioRoute, payload: payload, toDeviceId: deviceId)
        }
    }

    public func sendDtmfDigit(_ digit: String, callId: String, deviceId: String?) {
        let allowed = Set("0123456789*#")
        guard let ch = digit.first, allowed.contains(ch) else { return }
        let normalized = String(ch)
        sentDtmfDigits.append(normalized)
        if sentDtmfDigits.count > 24 {
            sentDtmfDigits = String(sentDtmfDigits.suffix(24))
        }
        let trigger = AutomationTriggerPayload(
            ruleId: "call_dtmf",
            eventKind: "dtmf_tone",
            parameters: [
                "callId": callId,
                "digit": normalized
            ]
        )
        Task {
            try? await router?.send(type: .automationTrigger, payload: trigger, toDeviceId: deviceId)
        }
    }

    public func resetForCallEnded() {
        isFallbackAudioActive = false
        sentDtmfDigits = ""
        activeRoute = .phoneEarpiece
        lastRouteStatusMessage = nil
    }

    public func handle(envelope: RawWireEnvelope) async {
        guard envelope.type == .callAudioRoute,
              let routePayload = try? envelope.decodePayload(CallAudioRoutePayload.self) else {
            return
        }
        let resolved = CallAudioRouteKind.fromWire(routePayload.route)
        activeRoute = routePayload.isActive ? resolved : .phoneEarpiece
        isFallbackAudioActive = routePayload.isActive && resolved == .macMtlsFallback
    }
}
