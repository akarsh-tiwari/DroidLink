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

/// Shared BLE Proximity ("Chipkao-Transfer") protocol specification matching Android & macOS byte-for-byte.
public enum DroidLinkBleSpec {
    public static let serviceUUIDString = "D401D110-7A42-4B9E-8C53-2F1E9D6A4B00"
    public static let serviceUUID = CBUUID(string: serviceUUIDString)
    public static let payloadVersion: UInt8 = 0x02
    public static let payloadLengthBytes: Int = 16
    public static let rotationWindowSeconds: Int64 = 30
    public static let triggerRssiDbm: Double = -52.0
    public static let releaseRssiDbm: Double = -62.0
    public static let triggerSustainSeconds: TimeInterval = 1.5
    public static let releaseSustainSeconds: TimeInterval = 2.0
    public static let staleTimeoutSeconds: TimeInterval = 3.5
    public static let dismissCooldownSeconds: TimeInterval = 8.0

    private static let kdfDomain = Data("droidlink-ble-proximity-v2".utf8)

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
        var windowBE = UInt32(truncatingIfNeeded: epochSeconds / rotationWindowSeconds).bigEndian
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

    public static func verifyEphemeralPayload(
        _ payload: Data,
        localFingerprint: String,
        candidatePeerFingerprint: String,
        nowEpochSeconds: Int64 = Int64(Date().timeIntervalSince1970)
    ) -> Bool {
        guard payload.count == payloadLengthBytes, payload[payload.startIndex] == payloadVersion else {
            return false
        }
        let base = payload.startIndex
        let advertisedWindow = payload.subdata(in: (base + 1)..<(base + 5)).withUnsafeBytes {
            Int64(Int32(bitPattern: $0.loadUnaligned(as: UInt32.self).bigEndian))
        }
        let currentWindow = nowEpochSeconds / rotationWindowSeconds
        guard abs(advertisedWindow - currentWindow) <= 1 else { return false }

        let advertisedTag = payload.subdata(in: (base + 5)..<(base + 8))
        guard advertisedTag == deviceTag(forFingerprint: candidatePeerFingerprint) else { return false }

        let key = deriveSharedProximityKey(fingerprintA: localFingerprint, fingerprintB: candidatePeerFingerprint)
        let header = payload.subdata(in: base..<(base + 8))
        let advertisedMac = payload.subdata(in: (base + 8)..<(base + 16))
        let expectedMac = Data(HMAC<SHA256>.authenticationCode(for: header, using: key).prefix(8))
        return DroidLinkCrypto.constantTimeEqual(advertisedMac, expectedMac)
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

    /// Parses the 16-byte beacon either from BLE service data or from the `"DL2:<32-hex>"` local-name advertisement used by CoreBluetooth peripherals on Apple platforms.
    public static func extractPayload(fromAdvertisementData advertisementData: [String: Any]) -> Data? {
        if let serviceData = advertisementData[CBAdvertisementDataServiceDataKey] as? [CBUUID: Data],
           let raw = serviceData[serviceUUID],
           raw.count == payloadLengthBytes {
            return raw
        }
        if let localName = advertisementData[CBAdvertisementDataLocalNameKey] as? String,
           localName.hasPrefix("DL2:") {
            let hex = String(localName.dropFirst(4))
            if let decoded = dataFromHex(hex), decoded.count == payloadLengthBytes {
                return decoded
            }
        }
        return nil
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
