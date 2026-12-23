// Built with DroidLink by Vaibhav Tripathi.

import Combine
import CoreBluetooth
import DroidLinkCore
import Foundation

public struct PendingProximityHandoff: Identifiable, Equatable, Sendable {
    public let id: String
    public let peerName: String
    public let rssiDbm: Int
    public let payloadKind: String
    public let summaryTitle: String
    public let incomingFromMac: Bool
}

/// Native iOS CoreBluetooth Central + Peripheral BLE Proximity ("Chipkao-Transfer") service.
/// Advertises rotating 16-byte HMAC-SHA256 beacons (`DL2:<HEX>`) and scans for the paired Mac
/// to display a live RSSI range indicator and trigger proximity file/clipboard handoffs.
@MainActor
public final class IOSBleProximityService: NSObject, ObservableObject, DroidLinkFeatureModule {
    @Published public private(set) var isEnabled: Bool = false
    @Published public private(set) var bluetoothStateText: String = "Idle"
    @Published public private(set) var smoothedRssiDbm: Double?
    @Published public private(set) var rangeBand: ProximityRangeBand = .outOfRange
    @Published public private(set) var isProximityTriggered: Bool = false
    @Published public private(set) var pendingHandoff: PendingProximityHandoff?

    public let handledTypes: Set<MessageType> = [
        .proximityHandoffIntent,
        .proximityHandoffConfirm,
        .proximityHandoffReject
    ]

    private weak var router: DroidLinkTransportRouter?
    private let rssiFilter = ProximityRssiFilter()
    private var localFingerprint: String = ""
    private var peerDeviceId: String = ""
    private var peerName: String = "Mac"
    private var peerFingerprint: String = ""

    private var centralManager: CBCentralManager?
    private var peripheralManager: CBPeripheralManager?
    private var rotationTimer: Timer?
    private var staleTimer: Timer?
    private var lastBeaconHex: String = ""

    public func attach(router: DroidLinkTransportRouter, localFingerprint: String) {
        self.router = router
        self.localFingerprint = localFingerprint
    }

    public func configure(peerDeviceId: String, peerName: String, peerFingerprint: String) {
        self.peerDeviceId = peerDeviceId
        self.peerName = peerName
        self.peerFingerprint = peerFingerprint
        if isEnabled {
            refreshPeripheralAdvertisement()
        }
    }

    public func start() {
        guard !isEnabled else { return }
        isEnabled = true
        bluetoothStateText = "Starting Bluetooth..."
        centralManager = CBCentralManager(delegate: self, queue: .main)
        peripheralManager = CBPeripheralManager(delegate: self, queue: .main)

        rotationTimer?.invalidate()
        rotationTimer = Timer.scheduledTimer(withTimeInterval: 15.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshPeripheralAdvertisement()
            }
        }
        staleTimer?.invalidate()
        staleTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.pruneStalePeers()
            }
        }
    }

    public func stop() {
        isEnabled = false
        rotationTimer?.invalidate()
        rotationTimer = nil
        staleTimer?.invalidate()
        staleTimer = nil
        centralManager?.stopScan()
        peripheralManager?.stopAdvertising()
        centralManager = nil
        peripheralManager = nil
        rssiFilter.reset()
        smoothedRssiDbm = nil
        rangeBand = .outOfRange
        isProximityTriggered = false
        pendingHandoff = nil
        bluetoothStateText = "Off"
    }

    public func triggerChipkaoHandoff(payloadKind: String = "clipboard", summaryTitle: String, totalBytes: Int64 = 0) {
        guard !peerDeviceId.isEmpty else { return }
        let handoffId = UUID().uuidString
        let tokenHex = lastBeaconHex.isEmpty ? generateCurrentBeaconHex() : lastBeaconHex
        let rssi = Int(smoothedRssiDbm?.rounded() ?? -48)
        let intent = ProximityHandoffIntentPayload(
            handoffId: handoffId,
            ephemeralTokenHex: tokenHex,
            rssiDbm: rssi,
            payloadKind: payloadKind,
            summaryTitle: summaryTitle,
            itemCount: 1,
            totalBytes: totalBytes
        )
        pendingHandoff = PendingProximityHandoff(
            id: handoffId,
            peerName: peerName,
            rssiDbm: rssi,
            payloadKind: payloadKind,
            summaryTitle: summaryTitle,
            incomingFromMac: false
        )
        Task {
            try? await router?.send(type: .proximityHandoffIntent, payload: intent, toDeviceId: peerDeviceId)
        }
    }

    public func confirmPendingHandoff() {
        guard let handoff = pendingHandoff else { return }
        pendingHandoff = nil
        Task {
            try? await router?.send(
                type: .proximityHandoffConfirm,
                payload: ProximityHandoffConfirmPayload(handoffId: handoff.id, accepted: true),
                toDeviceId: peerDeviceId.isEmpty ? nil : peerDeviceId
            )
        }
    }

    public func dismissPendingHandoff() {
        guard let handoff = pendingHandoff else { return }
        pendingHandoff = nil
        if !peerDeviceId.isEmpty {
            rssiFilter.dismiss(peerId: peerDeviceId, now: Date().timeIntervalSince1970)
        }
        isProximityTriggered = false
        Task {
            try? await router?.send(
                type: .proximityHandoffReject,
                payload: ProximityHandoffRejectPayload(handoffId: handoff.id, reason: "user_dismissed"),
                toDeviceId: peerDeviceId.isEmpty ? nil : peerDeviceId
            )
        }
    }

    public func handle(envelope: RawWireEnvelope) async {
        switch envelope.type {
        case .proximityHandoffIntent:
            guard let intent = try? envelope.decodePayload(ProximityHandoffIntentPayload.self) else { return }
            pendingHandoff = PendingProximityHandoff(
                id: intent.handoffId,
                peerName: peerName,
                rssiDbm: intent.rssiDbm,
                payloadKind: intent.payloadKind,
                summaryTitle: intent.summaryTitle,
                incomingFromMac: true
            )
        case .proximityHandoffConfirm, .proximityHandoffReject:
            pendingHandoff = nil
        default:
            break
        }
    }

    private func generateCurrentBeaconHex() -> String {
        guard !localFingerprint.isEmpty, !peerFingerprint.isEmpty else { return "" }
        let payload = DroidLinkBleSpec.generateEphemeralPayload(
            localFingerprint: localFingerprint,
            peerFingerprint: peerFingerprint
        )
        let hex = DroidLinkBleSpec.hexString(payload)
        lastBeaconHex = hex
        return hex
    }

    private func refreshPeripheralAdvertisement() {
        guard let pm = peripheralManager, pm.state == .poweredOn else { return }
        let hex = generateCurrentBeaconHex()
        guard !hex.isEmpty else { return }
        pm.stopAdvertising()
        pm.startAdvertising([
            CBAdvertisementDataServiceUUIDsKey: [DroidLinkBleSpec.serviceUUID],
            CBAdvertisementDataLocalNameKey: "DL2:\(hex)"
        ])
    }

    private func pruneStalePeers() {
        let expired = rssiFilter.pruneStale(now: Date().timeIntervalSince1970)
        if !expired.isEmpty {
            isProximityTriggered = false
            rangeBand = .outOfRange
            smoothedRssiDbm = nil
        }
    }
}

extension IOSBleProximityService: CBCentralManagerDelegate {
    nonisolated public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            switch central.state {
            case .poweredOn:
                self.bluetoothStateText = "Scanning & Advertising"
                central.scanForPeripherals(
                    withServices: [DroidLinkBleSpec.serviceUUID],
                    options: [CBCentralManagerScanOptionAllowDuplicatesKey: true]
                )
            case .poweredOff:
                self.bluetoothStateText = "Bluetooth Off"
            case .unauthorized:
                self.bluetoothStateText = "Permission Required"
            case .unsupported:
                self.bluetoothStateText = "BLE Unavailable"
            default:
                self.bluetoothStateText = "Initializing..."
            }
        }
    }

    nonisolated public func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let rssiInt = RSSI.intValue
        guard rssiInt < 0, rssiInt > -115 else { return }
        guard let payload = DroidLinkBleSpec.extractPayload(fromAdvertisementData: advertisementData) else { return }

        Task { @MainActor [weak self] in
            guard let self, !self.localFingerprint.isEmpty, !self.peerFingerprint.isEmpty else { return }
            guard DroidLinkBleSpec.verifyEphemeralPayload(
                payload,
                localFingerprint: self.localFingerprint,
                candidatePeerFingerprint: self.peerFingerprint
            ) else { return }

            let snap = self.rssiFilter.onSample(
                peerId: self.peerDeviceId.isEmpty ? peripheral.identifier.uuidString : self.peerDeviceId,
                rssiDbm: rssiInt,
                now: Date().timeIntervalSince1970
            )
            self.smoothedRssiDbm = snap.smoothedRssi
            self.rangeBand = snap.rangeBand
            let wasTriggered = self.isProximityTriggered
            self.isProximityTriggered = snap.isTriggered

            if snap.isTriggered && !wasTriggered && self.pendingHandoff == nil {
                self.pendingHandoff = PendingProximityHandoff(
                    id: UUID().uuidString,
                    peerName: self.peerName,
                    rssiDbm: Int(snap.smoothedRssi.rounded()),
                    payloadKind: "clipboard",
                    summaryTitle: "Tap to hand off to \(self.peerName)",
                    incomingFromMac: false
                )
            }
        }
    }
}

extension IOSBleProximityService: CBPeripheralManagerDelegate {
    nonisolated public func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            if peripheral.state == .poweredOn {
                self.refreshPeripheralAdvertisement()
            }
        }
    }
}
