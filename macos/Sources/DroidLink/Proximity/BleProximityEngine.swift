// Built with DroidLink by Vaibhav Tripathi.

import AppKit
import CoreBluetooth
import CryptoKit
import DroidLinkCore
import Foundation
import SwiftUI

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

/// Thread-safe per-peer BLE RSSI sample coalescer running on `bleQueue` before hopping to `@MainActor` (`[OPT-5]`).
/// Limits CoreBluetooth duplicate RSSI callbacks to at most 2 Hz (`0.5s` minimum interval) per peer.
public final class BleRssiCoalescer: @unchecked Sendable {
    public static let defaultMinIntervalSeconds: TimeInterval = 0.5 // Max 2 Hz per peer

    private let lock = NSLock()
    private let minIntervalSeconds: TimeInterval
    private var lastAcceptedByPeer: [String: TimeInterval] = [:]

    public init(minIntervalSeconds: TimeInterval = BleRssiCoalescer.defaultMinIntervalSeconds) {
        self.minIntervalSeconds = max(0.05, minIntervalSeconds)
    }

    public func shouldAccept(peerKey: String, now: TimeInterval) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if let last = lastAcceptedByPeer[peerKey], (now - last) < minIntervalSeconds {
            return false
        }
        lastAcceptedByPeer[peerKey] = now
        return true
    }

    public func reset() {
        lock.lock()
        lastAcceptedByPeer.removeAll()
        lock.unlock()
    }
}

/// CoreBluetooth Central + Peripheral proximity engine powering AirDrop-style "Chipkao-Transfer" on macOS.
/// - `[FIX-1]`: Advertises compact `"DL:<22-char Base64URL>"` beacons fitting cleanly within 31-byte BLE packets,
///   parses BOTH `ServiceData` and `LocalName` (`DL:` and legacy `DL2:`), and rotates/matches across ALL paired peers
///   using `DroidLinkCore`'s 15-minute `DroidLinkBleSpec` & `MultiPeerBleRotationScheduler`.
/// - `[OPT-5]`: Coalesces CoreBluetooth duplicate RSSI samples on `bleQueue` (max 2 Hz per peer) before hopping to
///   `@MainActor`, stops scanning/advertising on display sleep or zero paired peers, and stops `pruneTimer`
///   whenever the tracked peer map is empty.
@MainActor
public final class BleProximityEngine: NSObject, ObservableObject, DroidLinkFeatureModule {
    public static let multiPeerCycleIntervalSeconds: TimeInterval = 30.0

    @Published public private(set) var overlayState: ProximityOverlayState = .hidden
    @Published public private(set) var isBleRunning: Bool = false
    @Published public private(set) var isScanningActive: Bool = false
    @Published public private(set) var isAdvertisingActive: Bool = false
    @Published public private(set) var isDisplayAwake: Bool = true
    @Published public private(set) var lastObservedRssiDbm: Int?
    @Published public private(set) var lastAdvertisedLocalName: String?

    public let handledTypes: Set<MessageType> = [
        .proximityHandoffIntent,
        .proximityHandoffConfirm,
        .proximityHandoffReject
    ]

    public var onConfirmWifiHandoff: ((_ peerDeviceId: String, _ payloadTitle: String) -> Void)?
    /// Optional hook forwarding verified peer RSSI samples to Phase 2 `ProximityAutoLockManager`.
    public var onVerifiedPeerRssi: ((_ peerDeviceId: String, _ rssiDbm: Int, _ nowMs: Int64) -> Void)?
    /// Optional hook notified when a paired peer's BLE advertisement is verified.
    public var onVerifiedPeerDiscovered: ((_ peerDeviceId: String, _ peerName: String, _ certFingerprint: String) -> Void)?

    public var isPruneTimerActive: Bool { pruneTimer != nil }
    public var activeTrackedPeerCount: Int { trackedPeerLastSeen.count }
    public var pairedPeerCount: Int { pairedPeers.count }

    private weak var router: DroidLinkTransportRouter?
    private let keychain: DroidLinkKeychain
    private let rssiFilter = ProximityRssiFilter()
    private let rssiCoalescer = BleRssiCoalescer()
    private let bleQueue = DispatchQueue(label: "com.droidlink.macos.ble", qos: .utility)

    private var centralManager: CBCentralManager?
    private var peripheralManager: CBPeripheralManager?
    private var rotationScheduler: MultiPeerBleRotationScheduler?
    private var pairedPeers: [BlePairedPeer] = []
    private var trackedPeerLastSeen: [String: TimeInterval] = [:]
    private var ecoBleScanEnabled: Bool = true

    private nonisolated(unsafe) var rotationTimer: Timer?
    private nonisolated(unsafe) var pruneTimer: Timer?
    private nonisolated(unsafe) var workspaceObservers: [NSObjectProtocol] = []
    private var activePayloadSummaryProvider: () -> String

    public init(
        keychain: DroidLinkKeychain = .shared,
        router: DroidLinkTransportRouter? = nil,
        observeSystemEvents: Bool = true,
        activePayloadSummaryProvider: @escaping () -> String = { "Active Clipboard / Selected File" }
    ) {
        self.keychain = keychain
        self.router = router
        self.activePayloadSummaryProvider = activePayloadSummaryProvider
        super.init()
        reloadPairedPeersFromKeychain()
        if observeSystemEvents {
            installSleepObservers()
        }
    }

    deinit {
        rotationTimer?.invalidate()
        pruneTimer?.invalidate()
        let nc = NSWorkspace.shared.notificationCenter
        for obs in workspaceObservers {
            nc.removeObserver(obs)
        }
    }

    public func attach(router: DroidLinkTransportRouter) {
        self.router = router
    }

    public func start() {
        reloadPairedPeersFromKeychain()
        isBleRunning = true

        guard shouldRadioBeActive else {
            stopActiveRadiosLocked()
            return
        }

        if centralManager == nil {
            centralManager = CBCentralManager(delegate: self, queue: bleQueue, options: [CBCentralManagerOptionShowPowerAlertKey: false])
        }
        if peripheralManager == nil {
            peripheralManager = CBPeripheralManager(delegate: self, queue: bleQueue, options: [CBCentralManagerOptionShowPowerAlertKey: false])
        }

        scheduleRotationTimer()
        updateRadioActivityForCurrentState()
        // NOTE ([OPT-5]): Do NOT start `pruneTimer` here while trackedPeerLastSeen is empty.
        // It starts lazily only when the first tracked peer sample arrives.
    }

    public func stop() {
        rotationTimer?.invalidate()
        rotationTimer = nil
        stopPruneTimer()
        stopActiveRadiosLocked()
        centralManager = nil
        peripheralManager = nil
        isBleRunning = false
        trackedPeerLastSeen.removeAll()
        rssiFilter.reset()
        rssiCoalescer.reset()
        overlayState = .hidden
        ChipkaoOverlayPanelController.shared.hide()
    }

    /// Reloads all paired peers from the Keychain/TrustStore so multi-peer rotation & scanning stay synced.
    public func refreshPairedPeers() {
        reloadPairedPeersFromKeychain()
        if isBleRunning {
            if shouldRadioBeActive {
                if centralManager == nil {
                    centralManager = CBCentralManager(delegate: self, queue: bleQueue, options: [CBCentralManagerOptionShowPowerAlertKey: false])
                }
                if peripheralManager == nil {
                    peripheralManager = CBPeripheralManager(delegate: self, queue: bleQueue, options: [CBCentralManagerOptionShowPowerAlertKey: false])
                }
                scheduleRotationTimer()
                updateRadioActivityForCurrentState()
            } else {
                rotationTimer?.invalidate()
                rotationTimer = nil
                stopActiveRadiosLocked()
            }
        }
    }

    /// Updates display/system sleep state (`[OPT-5]`) — stops scanning & advertising on sleep.
    public func setDisplayAwake(_ awake: Bool) {
        guard isDisplayAwake != awake else { return }
        isDisplayAwake = awake
        if !awake {
            rotationTimer?.invalidate()
            rotationTimer = nil
            stopActiveRadiosLocked()
        } else if isBleRunning {
            refreshPairedPeers()
        }
    }

    /// Synchronizes BLE duty-cycle with Smart Eco Power Engine (`[FEAT-12]`).
    public func applyEcoPolicy(_ policy: EcoPowerPolicy) {
        let shouldEnable = policy.bleScanIntervalMs > 0
        guard ecoBleScanEnabled != shouldEnable else { return }
        ecoBleScanEnabled = shouldEnable
        if isBleRunning {
            if shouldRadioBeActive {
                scheduleRotationTimer()
                updateRadioActivityForCurrentState()
            } else {
                rotationTimer?.invalidate()
                rotationTimer = nil
                stopActiveRadiosLocked()
            }
        }
    }

    /// Exposes the CoreBluetooth advertisement dictionary for the next peer slot (`[FIX-1]`),
    /// using compact `"DL:<22-char Base64URL>"` local name fitting within 31-byte BLE packets.
    public func nextScheduledAdvertisement(
        epochSeconds: Int64 = Int64(Date().timeIntervalSince1970)
    ) -> (peer: BlePairedPeer, advertisementData: [String: Any], compactLocalName: String)? {
        reloadPairedPeersFromKeychain()
        guard let scheduled = rotationScheduler?.nextAdvertisement(epochSeconds: epochSeconds) else {
            return nil
        }
        let advData = DroidLinkBleSpec.buildAdvertisementData(payload: scheduled.payload)
        lastAdvertisedLocalName = scheduled.compactLocalName
        return (scheduled.peer, advData, scheduled.compactLocalName)
    }

    /// Testable coalescing gate (max 2 Hz per peer) matching `bleQueue` CoreBluetooth callback behavior (`[OPT-5]`).
    public func shouldAcceptCoalescedSample(peerKey: String, now: TimeInterval) -> Bool {
        rssiCoalescer.shouldAccept(peerKey: peerKey, now: now)
    }

    /// Processes either raw `ServiceData` or `LocalName` (`"DL:<22-char>"` or legacy `"DL2:<32-hex>"`)
    /// and matches across ALL paired peers (`[FIX-1]`).
    public func processDiscoveredAdvertisement(
        serviceData: Data?,
        localName: String?,
        rssiDbm: Int,
        now: TimeInterval = Date().timeIntervalSince1970
    ) {
        guard let payload = DroidLinkBleSpec.extractPayload(serviceData: serviceData, localName: localName) else {
            return
        }
        processDiscoveredPayload(payload, rssiDbm: rssiDbm, now: now)
    }

    public func processDiscoveredPayload(_ serviceData: Data, rssiDbm: Int, now: TimeInterval = Date().timeIntervalSince1970) {
        guard let localFp = (try? keychain.ensureIdentity())?.fingerprint else { return }
        reloadPairedPeersFromKeychain()
        guard !pairedPeers.isEmpty else { return }

        guard let matched = DroidLinkBleSpec.matchPayload(
            serviceData,
            localFingerprint: localFp,
            pairedPeers: pairedPeers,
            nowEpochSeconds: Int64(now)
        ) else { return }

        let peerId = matched.peer.peerId
        let peerName = matched.peer.displayName ?? keychain.trustedDevice(byId: peerId)?.name ?? "Android Phone"

        lastObservedRssiDbm = rssiDbm
        onVerifiedPeerRssi?(peerId, rssiDbm, Int64(now * 1000.0))
        onVerifiedPeerDiscovered?(peerId, peerName, matched.peer.certFingerprint)

        trackedPeerLastSeen[peerId] = now
        startPruneTimerIfNeeded()

        let snap = rssiFilter.onSample(peerId: peerId, rssiDbm: rssiDbm, timestamp: now)
        if snap.isTriggered {
            let summary = activePayloadSummaryProvider()
            let handoffId: String
            if case .nearbyReady(let existingId, let existingPeer, _, _, _, _, _) = overlayState, existingPeer == peerId {
                handoffId = existingId
            } else {
                handoffId = UUID().uuidString
            }
            overlayState = .nearbyReady(
                handoffId: handoffId,
                peerDeviceId: peerId,
                peerName: peerName,
                smoothedRssiDbm: Int(snap.smoothedRssi),
                ephemeralTokenHex: DroidLinkBleSpec.hexString(serviceData),
                payloadTitle: summary,
                incomingFromPhone: false
            )
            ChipkaoOverlayPanelController.shared.present(engine: self)
        } else if case .nearbyReady(_, let existingPeer, _, _, _, _, let incoming) = overlayState,
                  !incoming, existingPeer == peerId {
            overlayState = .hidden
            ChipkaoOverlayPanelController.shared.hide()
        }
    }

    /// Deterministically runs a single stale-peer prune cycle and stops `pruneTimer` as soon as the tracked peer map empties (`[OPT-5]`).
    @discardableResult
    public func pruneStalePeersNow(now: TimeInterval = Date().timeIntervalSince1970) -> [String] {
        let expiredTriggered = rssiFilter.pruneStale(now: now)
        var expiredAll = Set(expiredTriggered)
        for (peerId, lastSeen) in trackedPeerLastSeen where (now - lastSeen) >= DroidLinkBleSpec.staleTimeoutSeconds {
            expiredAll.insert(peerId)
        }
        for id in expiredAll {
            trackedPeerLastSeen.removeValue(forKey: id)
        }
        if !expiredAll.isEmpty,
           case .nearbyReady(_, let peerId, _, _, _, _, let incoming) = overlayState,
           !incoming, expiredAll.contains(peerId) {
            overlayState = .hidden
            ChipkaoOverlayPanelController.shared.hide()
        }
        if trackedPeerLastSeen.isEmpty {
            stopPruneTimer()
        }
        return Array(expiredAll)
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
            trackedPeerLastSeen.removeValue(forKey: peerId)
            if trackedPeerLastSeen.isEmpty { stopPruneTimer() }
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
            trackedPeerLastSeen.removeValue(forKey: peerId)
            if trackedPeerLastSeen.isEmpty { stopPruneTimer() }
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

    // MARK: - Internal Radio, Timer & Peer Management

    private var shouldRadioBeActive: Bool {
        isBleRunning && isDisplayAwake && !pairedPeers.isEmpty && ecoBleScanEnabled
    }

    private func reloadPairedPeersFromKeychain() {
        let trusted = keychain.loadTrustedDevices()
        let mapped = trusted.map {
            BlePairedPeer(peerId: $0.deviceId, certFingerprint: $0.certFingerprint, displayName: $0.name)
        }
        pairedPeers = mapped
        if let localFp = (try? keychain.ensureIdentity())?.fingerprint {
            if let scheduler = rotationScheduler {
                scheduler.updatePairedPeers(mapped)
            } else {
                rotationScheduler = MultiPeerBleRotationScheduler(localFingerprint: localFp, pairedPeers: mapped)
            }
        }
    }

    private func scheduleRotationTimer() {
        rotationTimer?.invalidate()
        rotationTimer = nil
        guard shouldRadioBeActive else { return }

        // Rotate every 30s when multiple peers are paired so every peer receives a beacon slot,
        // or strictly once per 15-minute (900s) rotation window for a single paired peer.
        let interval: TimeInterval = pairedPeers.count > 1
            ? Self.multiPeerCycleIntervalSeconds
            : TimeInterval(DroidLinkBleSpec.rotationWindowSeconds)
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.restartAdvertising()
            }
        }
        t.tolerance = min(15.0, interval * 0.1)
        RunLoop.main.add(t, forMode: .common)
        rotationTimer = t
    }

    private func startPruneTimerIfNeeded() {
        guard pruneTimer == nil, !trackedPeerLastSeen.isEmpty else { return }
        let t = Timer(timeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                _ = self.pruneStalePeersNow(now: Date().timeIntervalSince1970)
            }
        }
        t.tolerance = 0.5
        RunLoop.main.add(t, forMode: .common)
        pruneTimer = t
    }

    private func stopPruneTimer() {
        pruneTimer?.invalidate()
        pruneTimer = nil
    }

    private func updateRadioActivityForCurrentState() {
        guard shouldRadioBeActive else {
            stopActiveRadiosLocked()
            return
        }
        if let central = centralManager, central.state == .poweredOn, !isScanningActive {
            central.scanForPeripherals(
                withServices: [DroidLinkBleSpec.serviceUUID],
                options: [CBCentralManagerScanOptionAllowDuplicatesKey: true]
            )
            isScanningActive = true
        }
        restartAdvertising()
    }

    private func stopActiveRadiosLocked() {
        centralManager?.stopScan()
        peripheralManager?.stopAdvertising()
        isScanningActive = false
        isAdvertisingActive = false
    }

    private func restartAdvertising() {
        guard shouldRadioBeActive,
              let peripheral = peripheralManager, peripheral.state == .poweredOn,
              let next = nextScheduledAdvertisement() else {
            peripheralManager?.stopAdvertising()
            isAdvertisingActive = false
            return
        }
        peripheral.stopAdvertising()
        peripheral.startAdvertising(next.advertisementData)
        isAdvertisingActive = true
    }

    private func installSleepObservers() {
        let nc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.willSleepNotification] {
            let obs = nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.setDisplayAwake(false)
                }
            }
            workspaceObservers.append(obs)
        }
        for name in [NSWorkspace.screensDidWakeNotification, NSWorkspace.didWakeNotification] {
            let obs = nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.setDisplayAwake(true)
                }
            }
            workspaceObservers.append(obs)
        }
    }
}

extension BleProximityEngine: CBCentralManagerDelegate, CBPeripheralManagerDelegate {
    nonisolated public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let state = central.state
        Task { @MainActor [weak self] in
            guard let self else { return }
            if state == .poweredOn {
                self.updateRadioActivityForCurrentState()
            } else {
                self.isScanningActive = false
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
        guard rssiInt != 127 else { return }

        // `[OPT-5]`: Coalesce CoreBluetooth duplicate RSSI samples on `bleQueue` (max 2 Hz per peer)
        // BEFORE decoding or hopping onto `@MainActor`.
        let now = Date().timeIntervalSince1970
        let peerKey = peripheral.identifier.uuidString
        guard rssiCoalescer.shouldAccept(peerKey: peerKey, now: now) else { return }

        // `[FIX-1]`: Parse BOTH `ServiceData` and `LocalName` (`"DL:<22-char>"` & legacy `"DL2:<32-hex>"`).
        guard let payload = DroidLinkBleSpec.extractPayload(fromAdvertisementData: advertisementData),
              payload.count == DroidLinkBleSpec.payloadLengthBytes else { return }

        Task { @MainActor [weak self] in
            self?.processDiscoveredPayload(payload, rssiDbm: rssiInt, now: now)
        }
    }

    nonisolated public func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        let state = peripheral.state
        Task { @MainActor [weak self] in
            guard let self else { return }
            if state == .poweredOn {
                self.restartAdvertising()
            } else {
                self.isAdvertisingActive = false
            }
        }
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
