// Built with DroidLink by Vaibhav Tripathi.

import CoreBluetooth
#if canImport(CoreWLAN)
import CoreWLAN
#endif
import CryptoKit
import DroidLinkCore
import Foundation

public enum CellularNetworkType: UInt8, Codable, Equatable, Sendable {
    case none = 0
    case g3 = 1
    case lte = 2
    case nr5G = 3
    case wifiBridge = 4

    public var displayBadge: String {
        switch self {
        case .none: return "No Cell"
        case .g3: return "3G"
        case .lte: return "LTE"
        case .nr5G: return "5G"
        case .wifiBridge: return "Wi-Fi"
        }
    }
}

public struct InstantHotspotTelemetry: Equatable, Sendable {
    public let networkType: CellularNetworkType
    public let signalBars: Int
    public let batteryPercent: Int
    public let hotspotActive: Bool
    public let supports5Ghz: Bool
    public let epochSeconds: Int64

    public init(
        networkType: CellularNetworkType,
        signalBars: Int,
        batteryPercent: Int,
        hotspotActive: Bool,
        supports5Ghz: Bool = true,
        epochSeconds: Int64 = Int64(Date().timeIntervalSince1970)
    ) {
        self.networkType = networkType
        self.signalBars = max(0, min(4, signalBars))
        self.batteryPercent = max(0, min(100, batteryPercent))
        self.hotspotActive = hotspotActive
        self.supports5Ghz = supports5Ghz
        self.epochSeconds = epochSeconds
    }
}

public struct EphemeralHotspotCredentials: Equatable, Sendable {
    public let ssid: String
    public let passphrase: String
    public let band: String
    public let epochSeconds: Int64

    public init(
        ssid: String,
        passphrase: String,
        band: String = "5GHz",
        epochSeconds: Int64 = Int64(Date().timeIntervalSince1970)
    ) {
        self.ssid = ssid
        self.passphrase = passphrase
        self.band = band
        self.epochSeconds = epochSeconds
    }
}

public enum InstantHotspotJoinError: Error, Equatable, LocalizedError, Sendable {
    case wifiInterfaceUnavailable
    case wifiPoweredOff
    case locationPermissionMissing
    case networkNotFound(ssid: String)
    case associationFailed(reason: String)
    case requiresManualPhonePrompt(reason: String)

    public var errorDescription: String? {
        switch self {
        case .wifiInterfaceUnavailable:
            return "Mac Wi-Fi hardware is unavailable."
        case .wifiPoweredOff:
            return "Turn on Mac Wi-Fi to join your phone's Instant Hotspot."
        case .locationPermissionMissing:
            return "Grant Location Services permission to DroidLink in System Settings → Privacy & Security → Location Services so macOS allows Wi-Fi hotspot joining."
        case .networkNotFound(let ssid):
            return "Could not find phone hotspot \"\(ssid)\" nearby. Move closer and retry."
        case .associationFailed(let reason):
            return "Wi-Fi association failed: \(reason)"
        case .requiresManualPhonePrompt(let reason):
            return "Enable Hotspot on your phone: \(reason)"
        }
    }
}

/// `[FEAT-6]` Authenticated AES-256-GCM BLE GATT codec matching Android `InstantHotspotBleCodec` byte-for-byte.
public enum InstantHotspotBleCodec {
    public static let telemetryCharUUID = CBUUID(string: "D401D110-7A42-4B9E-8C53-2F1E9D6A4B01")
    public static let commandCharUUID = CBUUID(string: "D401D110-7A42-4B9E-8C53-2F1E9D6A4B02")
    public static let credentialsCharUUID = CBUUID(string: "D401D110-7A42-4B9E-8C53-2F1E9D6A4B03")

    public static let packetVersion: UInt8 = 0x03
    public static let kindTelemetry: UInt8 = 0x01
    public static let kindCommand: UInt8 = 0x02
    public static let kindCredentials: UInt8 = 0x03

    private static let kdfDomain = Data("droidlink-instant-hotspot-v3".utf8)
    private static let nonceLength = 12
    private static let tagLength = 16
    private static let flagHotspotActive: UInt8 = 0x01
    private static let flagSupports5Ghz: UInt8 = 0x02

    public static func deriveHotspotCipherKey(localFingerprint: String, peerFingerprint: String) -> SymmetricKey {
        let proximityKey = DroidLinkBleSpec.deriveSharedProximityKey(
            fingerprintA: localFingerprint,
            fingerprintB: peerFingerprint
        )
        let proximityBytes = proximityKey.withUnsafeBytes { Data($0) }
        let mac = HMAC<SHA256>.authenticationCode(for: proximityBytes, using: SymmetricKey(data: kdfDomain))
        return SymmetricKey(data: Data(mac))
    }

    public static func encryptTelemetry(
        _ telemetry: InstantHotspotTelemetry,
        localFingerprint: String,
        peerFingerprint: String,
        nonce: Data? = nil
    ) throws -> Data {
        var flags: UInt8 = 0
        if telemetry.hotspotActive { flags |= flagHotspotActive }
        if telemetry.supports5Ghz { flags |= flagSupports5Ghz }

        var plaintext = Data(capacity: 8)
        plaintext.append(telemetry.networkType.rawValue)
        plaintext.append(UInt8(max(0, min(4, telemetry.signalBars))))
        plaintext.append(UInt8(max(0, min(100, telemetry.batteryPercent))))
        plaintext.append(flags)
        var epochBE = UInt32(truncatingIfNeeded: telemetry.epochSeconds).bigEndian
        withUnsafeBytes(of: &epochBE) { plaintext.append(contentsOf: $0) }

        return try seal(
            kind: kindTelemetry,
            plaintext: plaintext,
            key: deriveHotspotCipherKey(localFingerprint: localFingerprint, peerFingerprint: peerFingerprint),
            nonceData: nonce
        )
    }

    public static func decryptTelemetry(
        _ packet: Data,
        localFingerprint: String,
        peerFingerprint: String
    ) -> InstantHotspotTelemetry? {
        guard let plaintext = open(
            packet: packet,
            expectedKind: kindTelemetry,
            key: deriveHotspotCipherKey(localFingerprint: localFingerprint, peerFingerprint: peerFingerprint)
        ), plaintext.count == 8 else {
            return nil
        }

        let base = plaintext.startIndex
        let netType = CellularNetworkType(rawValue: plaintext[base]) ?? .none
        let bars = Int(plaintext[base + 1])
        let battery = Int(plaintext[base + 2])
        let flags = plaintext[base + 3]
        let b0 = UInt32(plaintext[base + 4]) << 24
        let b1 = UInt32(plaintext[base + 5]) << 16
        let b2 = UInt32(plaintext[base + 6]) << 8
        let b3 = UInt32(plaintext[base + 7])
        let epochSec = Int64(b0 | b1 | b2 | b3)

        return InstantHotspotTelemetry(
            networkType: netType,
            signalBars: bars,
            batteryPercent: battery,
            hotspotActive: (flags & flagHotspotActive) != 0,
            supports5Ghz: (flags & flagSupports5Ghz) != 0,
            epochSeconds: epochSec
        )
    }

    public static func encryptCredentials(
        _ credentials: EphemeralHotspotCredentials,
        localFingerprint: String,
        peerFingerprint: String,
        nonce: Data? = nil
    ) throws -> Data {
        let ssidData = Data(credentials.ssid.utf8)
        let passData = Data(credentials.passphrase.utf8)
        guard ssidData.count <= 255, passData.count <= 255 else {
            throw NSError(domain: "DroidLink.InstantHotspot", code: 1, userInfo: [NSLocalizedDescriptionKey: "SSID/passphrase too long"])
        }
        let bandCode: UInt8
        if credentials.band.localizedCaseInsensitiveContains("6") {
            bandCode = 2
        } else if credentials.band.localizedCaseInsensitiveContains("5") {
            bandCode = 1
        } else {
            bandCode = 0
        }

        var plaintext = Data(capacity: 1 + ssidData.count + 1 + passData.count + 1 + 4)
        plaintext.append(UInt8(ssidData.count))
        plaintext.append(ssidData)
        plaintext.append(UInt8(passData.count))
        plaintext.append(passData)
        plaintext.append(bandCode)
        var epochBE = UInt32(truncatingIfNeeded: credentials.epochSeconds).bigEndian
        withUnsafeBytes(of: &epochBE) { plaintext.append(contentsOf: $0) }

        return try seal(
            kind: kindCredentials,
            plaintext: plaintext,
            key: deriveHotspotCipherKey(localFingerprint: localFingerprint, peerFingerprint: peerFingerprint),
            nonceData: nonce
        )
    }

    public static func decryptCredentials(
        _ packet: Data,
        localFingerprint: String,
        peerFingerprint: String
    ) -> EphemeralHotspotCredentials? {
        guard let plaintext = open(
            packet: packet,
            expectedKind: kindCredentials,
            key: deriveHotspotCipherKey(localFingerprint: localFingerprint, peerFingerprint: peerFingerprint)
        ), plaintext.count >= 7 else {
            return nil
        }

        var idx = plaintext.startIndex
        let ssidLen = Int(plaintext[idx])
        idx += 1
        guard idx + ssidLen + 1 + 1 + 4 <= plaintext.endIndex else { return nil }
        let ssidData = plaintext[idx..<(idx + ssidLen)]
        idx += ssidLen

        let passLen = Int(plaintext[idx])
        idx += 1
        guard idx + passLen + 1 + 4 <= plaintext.endIndex else { return nil }
        let passData = plaintext[idx..<(idx + passLen)]
        idx += passLen

        let bandCode = plaintext[idx]
        idx += 1

        let b0 = UInt32(plaintext[idx]) << 24
        let b1 = UInt32(plaintext[idx + 1]) << 16
        let b2 = UInt32(plaintext[idx + 2]) << 8
        let b3 = UInt32(plaintext[idx + 3])
        let epochSec = Int64(b0 | b1 | b2 | b3)

        guard let ssid = String(data: ssidData, encoding: .utf8),
              let passphrase = String(data: passData, encoding: .utf8) else {
            return nil
        }
        let band = bandCode == 2 ? "6GHz" : (bandCode == 1 ? "5GHz" : "2.4GHz")
        return EphemeralHotspotCredentials(ssid: ssid, passphrase: passphrase, band: band, epochSeconds: epochSec)
    }

    public static func encryptCommand(
        action: String,
        prefer5Ghz: Bool,
        localFingerprint: String,
        peerFingerprint: String,
        nonce: Data? = nil
    ) throws -> Data {
        let code: UInt8
        switch action.lowercased() {
        case "enable": code = 1
        case "disable": code = 2
        default: code = 0
        }
        let plaintext = Data([code, prefer5Ghz ? 1 : 0])
        return try seal(
            kind: kindCommand,
            plaintext: plaintext,
            key: deriveHotspotCipherKey(localFingerprint: localFingerprint, peerFingerprint: peerFingerprint),
            nonceData: nonce
        )
    }

    private static func seal(kind: UInt8, plaintext: Data, key: SymmetricKey, nonceData: Data?) throws -> Data {
        let aad = Data([packetVersion, kind])
        let gcmNonce: AES.GCM.Nonce
        if let nonceData {
            gcmNonce = try AES.GCM.Nonce(data: nonceData)
        } else {
            gcmNonce = AES.GCM.Nonce()
        }
        let box = try AES.GCM.seal(plaintext, using: key, nonce: gcmNonce, authenticating: aad)
        var out = Data(capacity: 2 + nonceLength + box.ciphertext.count + tagLength)
        out.append(aad)
        out.append(contentsOf: gcmNonce)
        out.append(box.ciphertext)
        out.append(box.tag)
        return out
    }

    private static func open(packet: Data, expectedKind: UInt8, key: SymmetricKey) -> Data? {
        guard packet.count >= 2 + nonceLength + tagLength else { return nil }
        let base = packet.startIndex
        guard packet[base] == packetVersion, packet[base + 1] == expectedKind else { return nil }

        let aad = packet.subdata(in: base..<(base + 2))
        let nonceSlice = packet.subdata(in: (base + 2)..<(base + 2 + nonceLength))
        let ctStart = base + 2 + nonceLength
        let tagStart = packet.endIndex - tagLength
        guard tagStart >= ctStart else { return nil }

        let ciphertext = packet.subdata(in: ctStart..<tagStart)
        let tag = packet.subdata(in: tagStart..<packet.endIndex)

        guard let nonce = try? AES.GCM.Nonce(data: nonceSlice),
              let box = try? AES.GCM.SealedBox(nonce: nonce, ciphertext: ciphertext, tag: tag) else {
            return nil
        }
        return try? AES.GCM.open(box, using: key, authenticating: aad)
    }
}

public protocol HotspotWiFiAssociator: Sendable {
    func currentWifiAssociatedSSID() -> String?
    func associate(ssid: String, passphrase: String) async -> Result<Void, InstantHotspotJoinError>
}

/// Live macOS `CoreWLAN` Wi-Fi associator (`CWInterface.associate`) strictly guarded with `#if canImport(CoreWLAN)`.
public struct CoreWLANHotspotAssociator: HotspotWiFiAssociator {
    public init() {}

    public func currentWifiAssociatedSSID() -> String? {
        #if canImport(CoreWLAN)
        return CWWiFiClient.shared().interface()?.ssid()
        #else
        return nil
        #endif
    }

    public func associate(ssid: String, passphrase: String) async -> Result<Void, InstantHotspotJoinError> {
        #if canImport(CoreWLAN)
        return await Task.detached(priority: .userInitiated) {
            guard let wifi = CWWiFiClient.shared().interface() else {
                return .failure(.wifiInterfaceUnavailable)
            }
            guard wifi.powerOn() else {
                return .failure(.wifiPoweredOff)
            }
            do {
                let networks = try wifi.scanForNetworks(withName: ssid)
                guard let target = networks.first else {
                    if wifi.ssid() == nil && networks.isEmpty {
                        // macOS 14+ redacts SSID scans when Location Services is denied
                        return .failure(.networkNotFound(ssid: ssid))
                    }
                    return .failure(.networkNotFound(ssid: ssid))
                }
                try wifi.associate(to: target, password: passphrase)
                return .success(())
            } catch let nsErr as NSError {
                let desc = nsErr.localizedDescription
                if desc.localizedCaseInsensitiveContains("location") || desc.localizedCaseInsensitiveContains("denied") || nsErr.code == -3931 {
                    return .failure(.locationPermissionMissing)
                }
                return .failure(.associationFailed(reason: desc))
            }
        }.value
        #else
        return .failure(.wifiInterfaceUnavailable)
        #endif
    }
}

public struct InstantHotspotPeerStatus: Identifiable, Equatable, Sendable {
    public var id: String { peerDeviceId }
    public let peerDeviceId: String
    public let peerName: String
    public let networkType: CellularNetworkType
    public let signalBars: Int
    public let batteryPercent: Int
    public let hotspotActive: Bool
    public let ssid: String?
    public let band: String?
    public let updatedAt: Date

    public init(
        peerDeviceId: String,
        peerName: String,
        networkType: CellularNetworkType,
        signalBars: Int,
        batteryPercent: Int,
        hotspotActive: Bool,
        ssid: String? = nil,
        band: String? = nil,
        updatedAt: Date = Date()
    ) {
        self.peerDeviceId = peerDeviceId
        self.peerName = peerName
        self.networkType = networkType
        self.signalBars = signalBars
        self.batteryPercent = batteryPercent
        self.hotspotActive = hotspotActive
        self.ssid = ssid
        self.band = band
        self.updatedAt = updatedAt
    }
}

public enum InstantHotspotConnectionState: Equatable, Sendable {
    case idle
    case requestingPhone(peerName: String)
    case joiningWifi(ssid: String)
    case connected(ssid: String, band: String)
    case failed(String)
}

/// `[FEAT-6]` macOS 1-Click BLE Instant Hotspot Client.
/// Displays `"Connect to <Phone> Hotspot"` in the Menu Bar Popover when Mac lacks Wi-Fi
/// and joins automatically via `CoreWLAN` (`CWInterface.associate`) without manual password entry.
@MainActor
public final class InstantHotspotClient: ObservableObject, DroidLinkFeatureModule {
    @Published public private(set) var isMacWithoutWifi: Bool = false
    @Published public private(set) var peerStatusByDevice: [String: InstantHotspotPeerStatus] = [:]
    @Published public private(set) var connectionState: InstantHotspotConnectionState = .idle
    @Published public private(set) var lastError: String?

    public let handledTypes: Set<MessageType> = [
        .hotspotStatus
    ]

    private weak var router: DroidLinkTransportRouter?
    private let associator: HotspotWiFiAssociator
    private let localFingerprintProvider: () -> String
    private let peerNameResolver: (String) -> String

    public init(
        router: DroidLinkTransportRouter? = nil,
        associator: HotspotWiFiAssociator = CoreWLANHotspotAssociator(),
        localFingerprintProvider: @escaping () -> String = { (try? DroidLinkKeychain.shared.ensureIdentity().fingerprint) ?? "" },
        peerNameResolver: @escaping (String) -> String = { id in
            DroidLinkKeychain.shared.trustedDevice(byId: id)?.name ?? "Phone"
        }
    ) {
        self.router = router
        self.associator = associator
        self.localFingerprintProvider = localFingerprintProvider
        self.peerNameResolver = peerNameResolver
        refreshWifiReachability()
    }

    public func attach(router: DroidLinkTransportRouter) {
        self.router = router
    }

    public func refreshWifiReachability() {
        isMacWithoutWifi = (associator.currentWifiAssociatedSSID() == nil)
    }

    public func updateWifiReachability(hasActiveWifi: Bool) {
        isMacWithoutWifi = !hasActiveWifi
    }

    public func shouldShowConnectPrompt(for deviceId: String?) -> Bool {
        if isMacWithoutWifi {
            return deviceId != nil || !peerStatusByDevice.isEmpty
        }
        if let id = deviceId, let status = peerStatusByDevice[id] {
            return status.hotspotActive || status.networkType == .nr5G || status.networkType == .lte
        }
        return false
    }

    public func connectButtonTitle(for deviceId: String?, fallbackName: String? = nil) -> String {
        let resolvedName = deviceId.flatMap { peerStatusByDevice[$0]?.peerName }
            ?? fallbackName
            ?? deviceId.map(peerNameResolver)
            ?? "Phone"
        if case .connected(let ssid, _) = connectionState {
            return "Connected: \(ssid)"
        }
        return "Connect to \(resolvedName) Hotspot"
    }

    /// Ingests an encrypted BLE GATT telemetry packet from a paired Android phone.
    @discardableResult
    public func ingestEncryptedBleTelemetry(
        _ packet: Data,
        peerDeviceId: String,
        peerName: String,
        peerFingerprint: String
    ) -> InstantHotspotTelemetry? {
        guard let telemetry = InstantHotspotBleCodec.decryptTelemetry(
            packet,
            localFingerprint: localFingerprintProvider(),
            peerFingerprint: peerFingerprint
        ) else {
            return nil
        }
        peerStatusByDevice[peerDeviceId] = InstantHotspotPeerStatus(
            peerDeviceId: peerDeviceId,
            peerName: peerName,
            networkType: telemetry.networkType,
            signalBars: telemetry.signalBars,
            batteryPercent: telemetry.batteryPercent,
            hotspotActive: telemetry.hotspotActive,
            ssid: peerStatusByDevice[peerDeviceId]?.ssid,
            band: telemetry.supports5Ghz ? "5GHz" : "2.4GHz"
        )
        return telemetry
    }

    /// Ingests encrypted ephemeral credentials received via BLE GATT and auto-joins Wi-Fi via CoreWLAN.
    public func ingestEncryptedBleCredentialsAndJoin(
        _ packet: Data,
        peerDeviceId: String,
        peerFingerprint: String
    ) async -> Result<EphemeralHotspotCredentials, InstantHotspotJoinError> {
        guard let creds = InstantHotspotBleCodec.decryptCredentials(
            packet,
            localFingerprint: localFingerprintProvider(),
            peerFingerprint: peerFingerprint
        ) else {
            let err = InstantHotspotJoinError.associationFailed(reason: "Failed to authenticate encrypted BLE hotspot credentials")
            connectionState = .failed(err.localizedDescription)
            lastError = err.localizedDescription
            return .failure(err)
        }
        let joinResult = await joinHotspot(ssid: creds.ssid, passphrase: creds.passphrase, band: creds.band)
        switch joinResult {
        case .success:
            return .success(creds)
        case .failure(let err):
            return .failure(err)
        }
    }

    public func requestConnectToHotspot(deviceId: String?, peerName: String? = nil, prefer5Ghz: Bool = true) {
        let name = peerName ?? deviceId.map(peerNameResolver) ?? "Phone"
        connectionState = .requestingPhone(peerName: name)
        lastError = nil
        let req = HotspotRequestPayload(action: "enable", prefer5Ghz: prefer5Ghz)
        Task {
            try? await router?.send(type: .hotspotRequest, payload: req, toDeviceId: deviceId)
        }
    }

    public func disconnectHotspot(deviceId: String?) {
        connectionState = .idle
        lastError = nil
        let req = HotspotRequestPayload(action: "disable", prefer5Ghz: true)
        Task {
            try? await router?.send(type: .hotspotRequest, payload: req, toDeviceId: deviceId)
        }
    }

    public func joinHotspot(ssid: String, passphrase: String, band: String = "5GHz") async -> Result<Void, InstantHotspotJoinError> {
        connectionState = .joiningWifi(ssid: ssid)
        lastError = nil
        let result = await associator.associate(ssid: ssid, passphrase: passphrase)
        switch result {
        case .success:
            isMacWithoutWifi = false
            connectionState = .connected(ssid: ssid, band: band)
            lastError = nil
        case .failure(let err):
            connectionState = .failed(err.localizedDescription)
            lastError = err.localizedDescription
        }
        return result
    }

    public func handle(envelope: RawWireEnvelope) async {
        guard envelope.type == .hotspotStatus,
              let status = try? envelope.decodePayload(HotspotStatusPayload.self) else {
            return
        }
        let name = peerNameResolver(envelope.deviceId)
        let existing = peerStatusByDevice[envelope.deviceId]
        peerStatusByDevice[envelope.deviceId] = InstantHotspotPeerStatus(
            peerDeviceId: envelope.deviceId,
            peerName: name,
            networkType: existing?.networkType ?? ((status.cellularSignalBars ?? 0) > 0 ? .nr5G : .none),
            signalBars: status.cellularSignalBars ?? existing?.signalBars ?? 0,
            batteryPercent: status.batteryPercent ?? existing?.batteryPercent ?? 0,
            hotspotActive: status.enabled,
            ssid: status.ssid,
            band: status.band
        )

        if status.enabled, let ssid = status.ssid, let passphrase = status.passphrase, !ssid.isEmpty {
            _ = await joinHotspot(ssid: ssid, passphrase: passphrase, band: status.band ?? "5GHz")
        } else if status.requiresUserPrompt {
            let reason = status.errorMessage ?? "Confirm Personal Hotspot on your Android device."
            let err = InstantHotspotJoinError.requiresManualPhonePrompt(reason: reason)
            connectionState = .failed(err.localizedDescription)
            lastError = err.localizedDescription
        } else if let msg = status.errorMessage, !msg.isEmpty {
            connectionState = .failed(msg)
            lastError = msg
        } else if !status.enabled {
            connectionState = .idle
        }
    }
}
