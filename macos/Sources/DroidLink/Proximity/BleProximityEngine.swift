import AppKit
import CoreBluetooth
import CryptoKit
import Foundation
import SwiftUI

/// Shared BLE Proximity ("Chipkao-Transfer") protocol specification matching Android `DroidLinkBleSpec` byte-for-byte.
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
        let a = fingerprintA.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let b = fingerprintB.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let ordered = a <= b ? "\(a):\(b)" : "\(b):\(a)"
        let mac = HMAC<SHA256>.authenticationCode(for: Data(ordered.utf8), using: SymmetricKey(data: kdfDomain))
        return SymmetricKey(data: Data(mac))
    }

    public static func deviceTag(forFingerprint fingerprint: String) -> Data {
        let normalized = fingerprint.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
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
        return constantTimeEqual(advertisedMac, expectedMac)
    }

    private static func constantTimeEqual(_ a: Data, _ b: Data) -> Bool {
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for (x, y) in zip(a, b) { diff |= (x ^ y) }
        return diff == 0
    }

    public static func hexString(_ data: Data) -> String {
        data.map { String(format: "%02X", $0) }.joined()
    }
}

public struct ProximityFilterSnapshot: Equatable, Sendable {
    public let peerId: String
    public let smoothedRssi: Double
    public let isTriggered: Bool
    public let sustainedSeconds: TimeInterval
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

public enum ProximityOverlayState: Equatable, Sendable {
    case hidden
    case nearbyReady(
        handoffId: String,
        peerDeviceId: String,
        peerName: String,
        smoothedRssiDbm: Int,
        ephemeralTokenHex: String,
        payloadTitle: String,
        incomingFromPhone: Bool
    )
    case handingOff(handoffId: String, peerName: String, payloadTitle: String)
    case completed(peerName: String, message: String)
}

/// CoreBluetooth Central + Peripheral proximity engine powering AirDrop-style "Chipkao-Transfer" on macOS.
@MainActor
public final class BleProximityEngine: NSObject, ObservableObject, DroidLinkFeatureModule {
    @Published public private(set) var overlayState: ProximityOverlayState = .hidden
    @Published public private(set) var isBleRunning: Bool = false
    @Published public private(set) var lastObservedRssiDbm: Int?

    public let handledTypes: Set<MessageType> = [
        .proximityHandoffIntent,
        .proximityHandoffConfirm,
        .proximityHandoffReject
    ]

    public var onConfirmWifiHandoff: ((_ peerDeviceId: String, _ payloadTitle: String) -> Void)?
    /// Optional hook forwarding verified peer RSSI samples to Phase 2 `ProximityAutoLockManager`.
    public var onVerifiedPeerRssi: ((_ peerDeviceId: String, _ rssiDbm: Int, _ nowMs: Int64) -> Void)?

    private weak var router: DroidLinkTransportRouter?
    private let keychain: DroidLinkKeychain
    private let rssiFilter = ProximityRssiFilter()
    private let bleQueue = DispatchQueue(label: "com.droidlink.macos.ble", qos: .userInitiated)
    private var centralManager: CBCentralManager?
    private var peripheralManager: CBPeripheralManager?
    private var rotationTimer: Timer?
    private var pruneTimer: Timer?
    private var activePayloadSummaryProvider: () -> String

    public init(
        keychain: DroidLinkKeychain = .shared,
        router: DroidLinkTransportRouter? = nil,
        activePayloadSummaryProvider: @escaping () -> String = { "Active Clipboard / Selected File" }
    ) {
        self.keychain = keychain
        self.router = router
        self.activePayloadSummaryProvider = activePayloadSummaryProvider
        super.init()
    }

    public func attach(router: DroidLinkTransportRouter) {
        self.router = router
    }

    public func start() {
        guard centralManager == nil else { return }
        centralManager = CBCentralManager(delegate: self, queue: bleQueue, options: [CBCentralManagerOptionShowPowerAlertKey: false])
        peripheralManager = CBPeripheralManager(delegate: self, queue: bleQueue, options: [CBPeripheralManagerOptionShowPowerAlertKey: false])
        isBleRunning = true

        rotationTimer?.invalidate()
        rotationTimer = Timer.scheduledTimer(withTimeInterval: TimeInterval(DroidLinkBleSpec.rotationWindowSeconds), repeats: true) { [weak self] _ in
            Task { @MainActor in self?.restartAdvertising() }
        }

        pruneTimer?.invalidate()
        pruneTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                let expired = self.rssiFilter.pruneStale(now: Date().timeIntervalSince1970)
                if case .nearbyReady(_, let peerId, _, _, _, _, let incoming) = self.overlayState,
                   !incoming, expired.contains(peerId) {
                    self.overlayState = .hidden
                    ChipkaoOverlayPanelController.shared.hide()
                }
            }
        }
    }

    public func stop() {
        rotationTimer?.invalidate()
        rotationTimer = nil
        pruneTimer?.invalidate()
        pruneTimer = nil
        centralManager?.stopScan()
        peripheralManager?.stopAdvertising()
        centralManager = nil
        peripheralManager = nil
        isBleRunning = false
        rssiFilter.reset()
        overlayState = .hidden
        ChipkaoOverlayPanelController.shared.hide()
    }

    private func restartAdvertising() {
        guard let peripheral = peripheralManager, peripheral.state == .poweredOn,
              let localFp = (try? keychain.ensureIdentity())?.fingerprint,
              let primaryPhone = keychain.loadTrustedDevices().first else { return }

        let payload = DroidLinkBleSpec.generateEphemeralPayload(
            localFingerprint: localFp,
            peerFingerprint: primaryPhone.certFingerprint
        )
        peripheral.stopAdvertising()
        // CoreBluetooth advertises the custom service UUID plus the rotating ephemeral token in local name / service data.
        let advData: [String: Any] = [
            CBAdvertisementDataServiceUUIDsKey: [DroidLinkBleSpec.serviceUUID],
            CBAdvertisementDataLocalNameKey: "DL2:\(DroidLinkBleSpec.hexString(payload))"
        ]
        peripheral.startAdvertising(advData)
    }

    public func processDiscoveredPayload(_ serviceData: Data, rssiDbm: Int, now: TimeInterval = Date().timeIntervalSince1970) {
        guard let localFp = (try? keychain.ensureIdentity())?.fingerprint else { return }
        let paired = keychain.loadTrustedDevices()
        guard let matched = paired.first(where: { phone in
            DroidLinkBleSpec.verifyEphemeralPayload(
                serviceData,
                localFingerprint: localFp,
                candidatePeerFingerprint: phone.certFingerprint,
                nowEpochSeconds: Int64(now)
            )
        }) else { return }

        lastObservedRssiDbm = rssiDbm
        onVerifiedPeerRssi?(matched.deviceId, rssiDbm, Int64(now * 1000.0))
        let snap = rssiFilter.onSample(peerId: matched.deviceId, rssiDbm: rssiDbm, timestamp: now)
        if snap.isTriggered {
            let summary = activePayloadSummaryProvider()
            let handoffId: String
            if case .nearbyReady(let existingId, let existingPeer, _, _, _, _, _) = overlayState, existingPeer == matched.deviceId {
                handoffId = existingId
            } else {
                handoffId = UUID().uuidString
            }
            overlayState = .nearbyReady(
                handoffId: handoffId,
                peerDeviceId: matched.deviceId,
                peerName: matched.name,
                smoothedRssiDbm: Int(snap.smoothedRssi),
                ephemeralTokenHex: DroidLinkBleSpec.hexString(serviceData),
                payloadTitle: summary,
                incomingFromPhone: false
            )
            ChipkaoOverlayPanelController.shared.present(engine: self)
        } else if case .nearbyReady(_, let existingPeer, _, _, _, _, let incoming) = overlayState,
                  !incoming, existingPeer == matched.deviceId {
            overlayState = .hidden
            ChipkaoOverlayPanelController.shared.hide()
        }
    }

    public func confirmHandoff() {
        guard case .nearbyReady(let handoffId, let peerId, let peerName, let rssi, let tokenHex, let payloadTitle, let incoming) = overlayState else {
            return
        }
        overlayState = .handingOff(handoffId: handoffId, peerName: peerName, payloadTitle: payloadTitle)
        Task {
            if incoming {
                try? await router?.send(
                    type: .proximityHandoffConfirm,
                    payload: ProximityHandoffConfirmPayload(handoffId: handoffId, accepted: true),
                    toDeviceId: peerId
                )
            } else {
                try? await router?.send(
                    type: .proximityHandoffIntent,
                    payload: ProximityHandoffIntentPayload(
                        handoffId: handoffId,
                        ephemeralTokenHex: tokenHex,
                        rssiDbm: rssi,
                        payloadKind: "file",
                        summaryTitle: payloadTitle
                    ),
                    toDeviceId: peerId
                )
                onConfirmWifiHandoff?(peerId, payloadTitle)
            }
            rssiFilter.dismiss(peerId: peerId, now: Date().timeIntervalSince1970)
            overlayState = .completed(peerName: peerName, message: "Sent \(payloadTitle) over mTLS Wi-Fi")
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            if case .completed = overlayState {
                overlayState = .hidden
                ChipkaoOverlayPanelController.shared.hide()
            }
        }
    }

    public func dismissOverlay() {
        if case .nearbyReady(let handoffId, let peerId, _, _, _, _, let incoming) = overlayState {
            rssiFilter.dismiss(peerId: peerId, now: Date().timeIntervalSince1970)
            if incoming {
                Task {
                    try? await router?.send(
                        type: .proximityHandoffReject,
                        payload: ProximityHandoffRejectPayload(handoffId: handoffId, reason: "Dismissed on Mac"),
                        toDeviceId: peerId
                    )
                }
            }
        }
        overlayState = .hidden
        ChipkaoOverlayPanelController.shared.hide()
    }

    public func handle(envelope: RawWireEnvelope) async {
        switch envelope.type {
        case .proximityHandoffIntent:
            if let intent = try? envelope.decodePayload(ProximityHandoffIntentPayload.self) {
                let name = keychain.trustedDevice(byId: envelope.deviceId)?.name ?? "Android Phone"
                overlayState = .nearbyReady(
                    handoffId: intent.handoffId,
                    peerDeviceId: envelope.deviceId,
                    peerName: name,
                    smoothedRssiDbm: intent.rssiDbm,
                    ephemeralTokenHex: intent.ephemeralTokenHex,
                    payloadTitle: intent.summaryTitle,
                    incomingFromPhone: true
                )
                ChipkaoOverlayPanelController.shared.present(engine: self)
            }
        case .proximityHandoffConfirm:
            if let confirm = try? envelope.decodePayload(ProximityHandoffConfirmPayload.self), confirm.accepted {
                onConfirmWifiHandoff?(envelope.deviceId, activePayloadSummaryProvider())
            }
        case .proximityHandoffReject:
            overlayState = .hidden
            ChipkaoOverlayPanelController.shared.hide()
        default:
            break
        }
    }
}

extension BleProximityEngine: CBCentralManagerDelegate, CBPeripheralManagerDelegate {
    nonisolated public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if central.state == .poweredOn {
            central.scanForPeripherals(
                withServices: [DroidLinkBleSpec.serviceUUID],
                options: [CBCentralManagerScanOptionAllowDuplicatesKey: true]
            )
        }
    }

    nonisolated public func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let rssiInt = RSSI.intValue
        guard rssiInt != 127 else { return }

        var extracted: Data?
        if let serviceData = advertisementData[CBAdvertisementDataServiceDataKey] as? [CBUUID: Data],
           let raw = serviceData[DroidLinkBleSpec.serviceUUID] {
            extracted = raw
        } else if let name = advertisementData[CBAdvertisementDataLocalNameKey] as? String,
                  name.hasPrefix("DL2:") {
            extracted = Self.hexToData(String(name.dropFirst(4)))
        }
        guard let payload = extracted, payload.count == DroidLinkBleSpec.payloadLengthBytes else { return }
        Task { @MainActor in
            self.processDiscoveredPayload(payload, rssiDbm: rssiInt)
        }
    }

    nonisolated public func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        if peripheral.state == .poweredOn {
            Task { @MainActor in
                self.restartAdvertising()
            }
        }
    }

    private nonisolated static func hexToData(_ hex: String) -> Data? {
        guard hex.count % 2 == 0 else { return nil }
        var data = Data(capacity: hex.count / 2)
        var idx = hex.startIndex
        while idx < hex.endIndex {
            let next = hex.index(idx, offsetBy: 2)
            guard let byte = UInt8(hex[idx..<next], radix: 16) else { return nil }
            data.append(byte)
            idx = next
        }
        return data
    }
}

// MARK: - Floating AirDrop-Style Chipkao-Transfer Overlay Panel

@MainActor
public final class ChipkaoOverlayPanelController {
    public static let shared = ChipkaoOverlayPanelController()
    private var panel: NSPanel?

    public func present(engine: BleProximityEngine) {
        if panel == nil {
            let p = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 370, height: 126),
                styleMask: [.nonactivatingPanel, .fullSizeContentView, .borderless],
                backing: .buffered,
                defer: false
            )
            p.isFloatingPanel = true
            p.level = .floating
            p.backgroundColor = .clear
            p.isOpaque = false
            p.hasShadow = true
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel = p
        }
        guard let panel else { return }
        panel.contentView = NSHostingView(rootView: ChipkaoProximityOverlayView(engine: engine))
        if let screen = NSScreen.main {
            let visible = screen.visibleFrame
            let x = visible.midX - 185
            let y = visible.maxY - 146
            panel.setFrameOrigin(NSPoint(x: x, y: y))
        }
        panel.orderFrontRegardless()
    }

    public func hide() {
        panel?.orderOut(nil)
    }
}

public struct ChipkaoProximityOverlayView: View {
    @ObservedObject var engine: BleProximityEngine

    public var body: some View {
        Group {
            switch engine.overlayState {
            case .nearbyReady(_, _, let peerName, let rssi, _, let payloadTitle, let incoming):
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        Image(systemName: "wave.3.right.circle.fill")
                            .font(.title2)
                            .foregroundStyle(.blue)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(incoming ? "Chipkao-Transfer from \(peerName)" : "Tap to Send to \(peerName)")
                                .font(.headline)
                            Text("\(payloadTitle) • \(rssi) dBm • mTLS Wi-Fi")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button { engine.dismissOverlay() } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                    Button {
                        engine.confirmHandoff()
                    } label: {
                        Label(incoming ? "Accept Handoff" : "1-Tap Send over Wi-Fi", systemImage: "bolt.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                }
            case .handingOff(_, let peerName, let payloadTitle):
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    VStack(alignment: .leading) {
                        Text("Handing off to \(peerName)…").font(.headline)
                        Text(payloadTitle).font(.caption).foregroundStyle(.secondary)
                    }
                }
            case .completed(_, let msg):
                Label(msg, systemImage: "checkmark.circle.fill")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.green)
            case .hidden:
                EmptyView()
            }
        }
        .padding(14)
        .frame(width: 370)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.accentColor.opacity(0.4), lineWidth: 1)
        )
    }
}
