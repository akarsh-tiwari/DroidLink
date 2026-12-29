// Built with DroidLink by Vaibhav Tripathi.

import CoreBluetooth
import CryptoKit
import Foundation

/// Distance band derived from smoothed BLE RSSI for live proximity UI indicators.
public enum ProximityRangeBand: String, Equatable, Sendable {
    case immediate = "Immediate (< 30 cm)"
    case near = "Near Desk"
    case far = "Across Room"
    case outOfRange = "Out of Range"

    public static func from(smoothedRssi: Double?) -> ProximityRangeBand {
        guard let rssi = smoothedRssi else { return .outOfRange }
        if rssi >= DroidLinkBleSpec.triggerRssiDbm { return .immediate }
        if rssi >= -68.0 { return .near }
        if rssi >= -86.0 { return .far }
        return .outOfRange
    }
}

/// Paired peer identity descriptor used for multi-peer BLE rotation & inbound matching.
public struct BlePairedPeer: Equatable, Hashable, Codable, Sendable {
    public let peerId: String
    public let certFingerprint: String
    public let displayName: String?

    public init(peerId: String, certFingerprint: String, displayName: String? = nil) {
        self.peerId = peerId
        self.certFingerprint = DroidLinkCrypto.normalizeFingerprint(certFingerprint)
        self.displayName = displayName
    }
}

/// Verified inbound BLE beacon match linking a discovered advertisement back to its paired peer.
public struct BleMatchedPeer: Equatable, Sendable {
    public let peer: BlePairedPeer
    public let payload: Data
    public let windowIndex: Int64

    public init(peer: BlePairedPeer, payload: Data, windowIndex: Int64) {
        self.peer = peer
        self.payload = payload
        self.windowIndex = windowIndex
    }
}

/// Prepared BLE advertisement bundle for a single paired peer within a 15-minute rotation window.
public struct BlePeerAdvertisement: Equatable, Sendable {
    public let peer: BlePairedPeer
    public let payload: Data
    public let compactLocalName: String
    public let windowIndex: Int64

    public init(peer: BlePairedPeer, payload: Data, compactLocalName: String, windowIndex: Int64) {
        self.peer = peer
        self.payload = payload
        self.compactLocalName = compactLocalName
        self.windowIndex = windowIndex
    }
}

/// Shared BLE Proximity ("Chipkao-Transfer") protocol specification matching Android, macOS, and iOS byte-for-byte.
/// `[OPT-1]` & `[FIX-1]`:
/// - 15-minute (`900s`) rotation window to reduce wakeups and BLE churn.
/// - Compact URL-safe Base64 without padding (`"DL:"` + 22 chars = 25 ASCII bytes) fitting cleanly
///   within the 31-byte legacy BLE advertisement packet alongside the 128-bit service UUID.
/// - Parses BOTH `ServiceData` and `LocalName` (`"DL:<22-b64url>"` and legacy `"DL2:<32-hex>"`).
/// - Rotates and matches across ALL paired peers (never only the first peer).
public enum DroidLinkBleSpec {
    public static let serviceUUIDString = "D401D110-7A42-4B9E-8C53-2F1E9D6A4B00"
    public static let serviceUUID = CBUUID(string: serviceUUIDString)
    public static let payloadVersion: UInt8 = 0x02
    public static let payloadLengthBytes: Int = 16
    public static let rotationWindowSeconds: Int64 = 900
    public static let compactLocalNamePrefix: String = "DL:"
    public static let legacyLocalNamePrefix: String = "DL2:"
    public static let compactBase64UrlLength: Int = 22
    public static let compactLocalNameLength: Int = 25 // "DL:" (3) + 22 Base64URL chars
    public static let maxBleLegacyAdvPayloadBytes: Int = 31
    public static let triggerRssiDbm: Double = -52.0
    public static let releaseRssiDbm: Double = -62.0
    public static let triggerSustainSeconds: TimeInterval = 1.5
    public static let releaseSustainSeconds: TimeInterval = 2.0
    public static let staleTimeoutSeconds: TimeInterval = 3.5
    public static let dismissCooldownSeconds: TimeInterval = 8.0

    private static let kdfDomain = Data("droidlink-ble-proximity-v2".utf8)

    public static func windowIndex(forEpochSeconds epochSeconds: Int64) -> Int64 {
        if epochSeconds >= 0 {
            return epochSeconds / rotationWindowSeconds
        }
        return (epochSeconds - rotationWindowSeconds + 1) / rotationWindowSeconds
    }

    public static func deriveSharedProximityKey(fingerprintA: String, fingerprintB: String) -> SymmetricKey {
        let a = DroidLinkCrypto.normalizeFingerprint(fingerprintA).uppercased()
        let b = DroidLinkCrypto.normalizeFingerprint(fingerprintB).uppercased()
        let ordered = a <= b ? "\(a):\(b)" : "\(b):\(a)"
        let mac = HMAC<SHA256>.authenticationCode(for: Data(ordered.utf8), using: SymmetricKey(data: kdfDomain))
        return SymmetricKey(data: Data(mac))
    }

    public static func deviceTag(forFingerprint fingerprint: String) -> Data {
        let normalized = DroidLinkCrypto.normalizeFingerprint(fingerprint).uppercased()
        let digest = SHA256.hash(data: Data(normalized.utf8))
        return Data(digest.prefix(3))
    }

    public static func generateEphemeralPayload(
        localFingerprint: String,
        peerFingerprint: String,
        epochSeconds: Int64 = Int64(Date().timeIntervalSince1970)
    ) -> Data {
        let key = deriveSharedProximityKey(fingerprintA: localFingerprint, fingerprintB: peerFingerprint)
        var windowBE = UInt32(truncatingIfNeeded: windowIndex(forEpochSeconds: epochSeconds)).bigEndian
        let tag = deviceTag(forFingerprint: localFingerprint)

        var header = Data(capacity: 8)
        header.append(payloadVersion)
        withUnsafeBytes(of: &windowBE) { header.append(contentsOf: $0) }
        header.append(tag)

        let fullMac = HMAC<SHA256>.authenticationCode(for: header, using: key)
        var payload = Data(capacity: payloadLengthBytes)
        payload.append(header)
        payload.append(contentsOf: fullMac.prefix(8))
        return payload
    }

    public static func extractWindowIndex(from payload: Data) -> Int64? {
        guard payload.count == payloadLengthBytes,
              payload[payload.startIndex] == payloadVersion else {
            return nil
        }
        let base = payload.startIndex
        let b0 = UInt32(payload[base + 1]) << 24
        let b1 = UInt32(payload[base + 2]) << 16
        let b2 = UInt32(payload[base + 3]) << 8
        let b3 = UInt32(payload[base + 4])
        return Int64(Int32(bitPattern: b0 | b1 | b2 | b3))
    }

    public static func verifyEphemeralPayload(
        _ payload: Data,
        localFingerprint: String,
        candidatePeerFingerprint: String,
        nowEpochSeconds: Int64 = Int64(Date().timeIntervalSince1970)
    ) -> Bool {
        guard let advertisedWindow = extractWindowIndex(from: payload) else {
            return false
        }
        let currentWindow = windowIndex(forEpochSeconds: nowEpochSeconds)
        guard abs(advertisedWindow - currentWindow) <= 1 else { return false }

        let base = payload.startIndex
        let advertisedTag = payload.subdata(in: (base + 5)..<(base + 8))
        guard advertisedTag == deviceTag(forFingerprint: candidatePeerFingerprint) else { return false }

        let key = deriveSharedProximityKey(fingerprintA: localFingerprint, fingerprintB: candidatePeerFingerprint)
        let header = payload.subdata(in: base..<(base + 8))
        let advertisedMac = payload.subdata(in: (base + 8)..<(base + 16))
        let expectedMac = Data(HMAC<SHA256>.authenticationCode(for: header, using: key).prefix(8))
        return DroidLinkCrypto.constantTimeEqual(advertisedMac, expectedMac)
    }

    // MARK: - Compact Base64URL & Legacy Hex Codecs

    public static func encodeBase64URLNoPadding(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    public static func decodeBase64URLNoPadding(_ encoded: String) -> Data? {
        let trimmed = encoded.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard trimmed.unicodeScalars.allSatisfy({ scalar in
            (scalar >= "A" && scalar <= "Z") ||
            (scalar >= "a" && scalar <= "z") ||
            (scalar >= "0" && scalar <= "9") ||
            scalar == "-" || scalar == "_"
        }) else {
            return nil
        }
        var standard = trimmed
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = standard.count % 4
        if remainder == 1 { return nil }
        if remainder > 0 {
            standard.append(String(repeating: "=", count: 4 - remainder))
        }
        return Data(base64Encoded: standard)
    }

    /// Encodes the 16-byte rotating HMAC beacon into `"DL:"` + 22 URL-safe Base64 characters (25 bytes total),
    /// ensuring the complete LocalName AD record (2-byte header + 25 bytes = 27 bytes) fits cleanly in a 31-byte BLE packet.
    public static func encodeCompactLocalName(_ payload: Data) -> String {
        "\(compactLocalNamePrefix)\(encodeBase64URLNoPadding(payload))"
    }

    /// Parses either compact `"DL:<22-char Base64URL>"` or backward-compatible legacy `"DL2:<32-char hex>"`.
    public static func decodeLocalName(_ localName: String) -> Data? {
        let trimmed = localName.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix(compactLocalNamePrefix) {
            let body = String(trimmed.dropFirst(compactLocalNamePrefix.count))
            guard body.count == compactBase64UrlLength,
                  let decoded = decodeBase64URLNoPadding(body),
                  decoded.count == payloadLengthBytes else {
                return nil
            }
            return decoded
        }
        if trimmed.hasPrefix(legacyLocalNamePrefix) {
            let hex = String(trimmed.dropFirst(legacyLocalNamePrefix.count))
            if let decoded = dataFromHex(hex), decoded.count == payloadLengthBytes {
                return decoded
            }
        }
        return nil
    }

    public static func hexString(_ data: Data) -> String {
        data.map { String(format: "%02X", $0) }.joined()
    }

    public static func dataFromHex(_ hex: String) -> Data? {
        let cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.count % 2 == 0, !cleaned.isEmpty else { return nil }
        var result = Data(capacity: cleaned.count / 2)
        var idx = cleaned.startIndex
        while idx < cleaned.endIndex {
            let next = cleaned.index(idx, offsetBy: 2)
            guard let byte = UInt8(cleaned[idx..<next], radix: 16) else { return nil }
            result.append(byte)
            idx = next
        }
        return result
    }

    /// Pure platform-neutral extractor supporting BOTH raw 16-byte `ServiceData` and compact/legacy `LocalName`.
    public static func extractPayload(serviceData: Data?, localName: String?) -> Data? {
        if let raw = serviceData, raw.count == payloadLengthBytes {
            return raw
        }
        if let localName, let decoded = decodeLocalName(localName) {
            return decoded
        }
        return nil
    }

    /// Parses the 16-byte beacon from CoreBluetooth advertisement dictionary (`ServiceData` or `LocalName`).
    public static func extractPayload(fromAdvertisementData advertisementData: [String: Any]) -> Data? {
        let serviceMap = advertisementData[CBAdvertisementDataServiceDataKey] as? [CBUUID: Data]
        let serviceRaw = serviceMap?[serviceUUID]
        let localName = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        return extractPayload(serviceData: serviceRaw, localName: localName)
    }

    /// Builds a CoreBluetooth advertisement dictionary using the compact 25-byte `"DL:<b64url>"` local name.
    public static func buildAdvertisementData(payload: Data) -> [String: Any] {
        [
            CBAdvertisementDataServiceUUIDsKey: [serviceUUID],
            CBAdvertisementDataLocalNameKey: encodeCompactLocalName(payload)
        ]
    }

    // MARK: - Multi-Peer Beacon Generation & Matching

    /// Generates rotating 15-minute beacons for EVERY paired peer (never only the first peer).
    public static func generateAdvertisementsForAllPeers(
        localFingerprint: String,
        pairedPeers: [BlePairedPeer],
        epochSeconds: Int64 = Int64(Date().timeIntervalSince1970)
    ) -> [BlePeerAdvertisement] {
        let window = windowIndex(forEpochSeconds: epochSeconds)
        return pairedPeers.map { peer in
            let payload = generateEphemeralPayload(
                localFingerprint: localFingerprint,
                peerFingerprint: peer.certFingerprint,
                epochSeconds: epochSeconds
            )
            return BlePeerAdvertisement(
                peer: peer,
                payload: payload,
                compactLocalName: encodeCompactLocalName(payload),
                windowIndex: window
            )
        }
    }

    /// Matches a raw 16-byte BLE payload against ALL paired peers (never stopping at only the first peer).
    public static func matchPayload(
        _ payload: Data,
        localFingerprint: String,
        pairedPeers: [BlePairedPeer],
        nowEpochSeconds: Int64 = Int64(Date().timeIntervalSince1970)
    ) -> BleMatchedPeer? {
        guard let window = extractWindowIndex(from: payload) else { return nil }
        for peer in pairedPeers {
            if verifyEphemeralPayload(
                payload,
                localFingerprint: localFingerprint,
                candidatePeerFingerprint: peer.certFingerprint,
                nowEpochSeconds: nowEpochSeconds
            ) {
                return BleMatchedPeer(peer: peer, payload: payload, windowIndex: window)
            }
        }
        return nil
    }

    /// Extracts from either `ServiceData` or `LocalName` and matches across ALL paired peers.
    public static func matchAdvertisement(
        serviceData: Data?,
        localName: String?,
        localFingerprint: String,
        pairedPeers: [BlePairedPeer],
        nowEpochSeconds: Int64 = Int64(Date().timeIntervalSince1970)
    ) -> BleMatchedPeer? {
        guard let payload = extractPayload(serviceData: serviceData, localName: localName) else {
            return nil
        }
        return matchPayload(
            payload,
            localFingerprint: localFingerprint,
            pairedPeers: pairedPeers,
            nowEpochSeconds: nowEpochSeconds
        )
    }

    /// Extracts from CoreBluetooth advertisement dictionary (`ServiceData` or `LocalName`) and matches across ALL paired peers.
    public static func matchAdvertisement(
        fromAdvertisementData advertisementData: [String: Any],
        localFingerprint: String,
        pairedPeers: [BlePairedPeer],
        nowEpochSeconds: Int64 = Int64(Date().timeIntervalSince1970)
    ) -> BleMatchedPeer? {
        guard let payload = extractPayload(fromAdvertisementData: advertisementData) else {
            return nil
        }
        return matchPayload(
            payload,
            localFingerprint: localFingerprint,
            pairedPeers: pairedPeers,
            nowEpochSeconds: nowEpochSeconds
        )
    }
}

/// Deterministic multi-peer round-robin BLE advertisement scheduler (`[FIX-1]`).
/// Ensures peripheral broadcasting cycles fairly through ALL paired peers instead of pinning only the first peer.
public final class MultiPeerBleRotationScheduler: @unchecked Sendable {
    private let lock = NSLock()
    private var localFingerprint: String
    private var peers: [BlePairedPeer]
    private var currentPeerIndex: Int = 0

    public init(localFingerprint: String, pairedPeers: [BlePairedPeer] = []) {
        self.localFingerprint = DroidLinkCrypto.normalizeFingerprint(localFingerprint)
        self.peers = pairedPeers
    }

    public func updatePairedPeers(_ newPeers: [BlePairedPeer]) {
        lock.lock()
        defer { lock.unlock() }
        self.peers = newPeers
        if peers.isEmpty {
            currentPeerIndex = 0
        } else {
            currentPeerIndex = currentPeerIndex % peers.count
        }
    }

    public func pairedPeersSnapshot() -> [BlePairedPeer] {
        lock.lock()
        defer { lock.unlock() }
        return peers
    }

    /// Returns the advertisement for the active peer slot and advances to the next peer for subsequent rotation ticks.
    public func nextAdvertisement(epochSeconds: Int64 = Int64(Date().timeIntervalSince1970)) -> BlePeerAdvertisement? {
        lock.lock()
        defer { lock.unlock() }
        guard !peers.isEmpty else { return nil }
        let idx = currentPeerIndex % peers.count
        let peer = peers[idx]
        currentPeerIndex = (idx + 1) % peers.count

        let payload = DroidLinkBleSpec.generateEphemeralPayload(
            localFingerprint: localFingerprint,
            peerFingerprint: peer.certFingerprint,
            epochSeconds: epochSeconds
        )
        return BlePeerAdvertisement(
            peer: peer,
            payload: payload,
            compactLocalName: DroidLinkBleSpec.encodeCompactLocalName(payload),
            windowIndex: DroidLinkBleSpec.windowIndex(forEpochSeconds: epochSeconds)
        )
    }

    /// Matches an inbound advertisement (`ServiceData` or `LocalName`) against ALL configured paired peers.
    public func matchInbound(
        serviceData: Data?,
        localName: String?,
        nowEpochSeconds: Int64 = Int64(Date().timeIntervalSince1970)
    ) -> BleMatchedPeer? {
        lock.lock()
        let fp = localFingerprint
        let snapshot = peers
        lock.unlock()
        return DroidLinkBleSpec.matchAdvertisement(
            serviceData: serviceData,
            localName: localName,
            localFingerprint: fp,
            pairedPeers: snapshot,
            nowEpochSeconds: nowEpochSeconds
        )
    }
}

public struct ProximityFilterSnapshot: Equatable, Sendable {
    public let peerId: String
    public let smoothedRssi: Double
    public let isTriggered: Bool
    public let sustainedSeconds: TimeInterval

    public init(peerId: String, smoothedRssi: Double, isTriggered: Bool, sustainedSeconds: TimeInterval) {
        self.peerId = peerId
        self.smoothedRssi = smoothedRssi
        self.isTriggered = isTriggered
        self.sustainedSeconds = sustainedSeconds
    }

    public var rangeBand: ProximityRangeBand {
        ProximityRangeBand.from(smoothedRssi: smoothedRssi)
    }
}

/// Pure deterministic EMA + hysteresis filter for BLE Chipkao-Transfer proximity detection.
public final class ProximityRssiFilter: @unchecked Sendable {
    private struct Track {
        var smoothedRssi: Double
        var aboveSince: TimeInterval?
        var belowSince: TimeInterval?
        var triggered: Bool = false
        var lastSeen: TimeInterval
        var dismissedUntil: TimeInterval = 0
    }

    private let alpha: Double
    private let triggerThreshold: Double
    private let releaseThreshold: Double
    private let triggerSustain: TimeInterval
    private let releaseSustain: TimeInterval
    private let staleTimeout: TimeInterval
    private let dismissCooldown: TimeInterval
    private let lock = NSLock()
    private var tracks: [String: Track] = [:]

    public init(
        alpha: Double = 0.35,
        triggerThreshold: Double = DroidLinkBleSpec.triggerRssiDbm,
        releaseThreshold: Double = DroidLinkBleSpec.releaseRssiDbm,
        triggerSustain: TimeInterval = DroidLinkBleSpec.triggerSustainSeconds,
        releaseSustain: TimeInterval = DroidLinkBleSpec.releaseSustainSeconds,
        staleTimeout: TimeInterval = DroidLinkBleSpec.staleTimeoutSeconds,
        dismissCooldown: TimeInterval = DroidLinkBleSpec.dismissCooldownSeconds
    ) {
        self.alpha = alpha
        self.triggerThreshold = triggerThreshold
        self.releaseThreshold = releaseThreshold
        self.triggerSustain = triggerSustain
        self.releaseSustain = releaseSustain
        self.staleTimeout = staleTimeout
        self.dismissCooldown = dismissCooldown
    }

    public func onSample(peerId: String, rssiDbm: Int, now: TimeInterval) -> ProximityFilterSnapshot {
        onSample(peerId: peerId, rssiDbm: rssiDbm, timestamp: now)
    }

    public func onSample(peerId: String, rssiDbm: Int, timestamp: TimeInterval) -> ProximityFilterSnapshot {
        lock.lock()
        defer { lock.unlock() }

        let clamped = Double(max(-110, min(0, rssiDbm)))
        guard var track = tracks[peerId] else {
            let fresh = Track(
                smoothedRssi: clamped,
                aboveSince: clamped > triggerThreshold ? timestamp : nil,
                belowSince: nil,
                triggered: false,
                lastSeen: timestamp
            )
            tracks[peerId] = fresh
            return ProximityFilterSnapshot(peerId: peerId, smoothedRssi: clamped, isTriggered: false, sustainedSeconds: 0)
        }

        track.lastSeen = timestamp
        track.smoothedRssi = alpha * clamped + (1.0 - alpha) * track.smoothedRssi

        if timestamp < track.dismissedUntil {
            track.triggered = false
            track.aboveSince = nil
            track.belowSince = nil
            tracks[peerId] = track
            return ProximityFilterSnapshot(peerId: peerId, smoothedRssi: track.smoothedRssi, isTriggered: false, sustainedSeconds: 0)
        }

        if !track.triggered {
            if track.smoothedRssi > triggerThreshold {
                let start = track.aboveSince ?? timestamp
                track.aboveSince = start
                let sustained = max(0, timestamp - start)
                if sustained >= triggerSustain {
                    track.triggered = true
                    track.belowSince = nil
                }
                tracks[peerId] = track
                return ProximityFilterSnapshot(peerId: peerId, smoothedRssi: track.smoothedRssi, isTriggered: track.triggered, sustainedSeconds: sustained)
            } else {
                track.aboveSince = nil
                tracks[peerId] = track
                return ProximityFilterSnapshot(peerId: peerId, smoothedRssi: track.smoothedRssi, isTriggered: false, sustainedSeconds: 0)
            }
        } else {
            if track.smoothedRssi < releaseThreshold {
                let start = track.belowSince ?? timestamp
                track.belowSince = start
                if timestamp - start >= releaseSustain {
                    track.triggered = false
                    track.aboveSince = nil
                    track.belowSince = nil
                }
            } else {
                track.belowSince = nil
            }
            let sustained = track.aboveSince.map { max(0, timestamp - $0) } ?? triggerSustain
            tracks[peerId] = track
            return ProximityFilterSnapshot(peerId: peerId, smoothedRssi: track.smoothedRssi, isTriggered: track.triggered, sustainedSeconds: sustained)
        }
    }

    public func dismiss(peerId: String, now: TimeInterval) {
        lock.lock()
        defer { lock.unlock() }
        guard var track = tracks[peerId] else { return }
        track.triggered = false
        track.aboveSince = nil
        track.belowSince = nil
        track.dismissedUntil = now + dismissCooldown
        tracks[peerId] = track
    }

    public func pruneStale(now: TimeInterval) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        var expired: [String] = []
        for (id, track) in tracks where now - track.lastSeen >= staleTimeout {
            if track.triggered { expired.append(id) }
            tracks.removeValue(forKey: id)
        }
        return expired
    }

    public func reset() {
        lock.lock()
        tracks.removeAll()
        lock.unlock()
    }
}
