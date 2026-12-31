// Built with DroidLink by Vaibhav Tripathi.

import AppKit
import Combine
import DroidLinkCore
import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// User-selected transport preference for the Overview Bento switcher.
public enum TransportPreferenceMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case usbDirect = "USB Direct"
    case wifi5GHz = "5 GHz Wi-Fi"
    case vpnP2p = "VPN P2P"
    case bleProximity = "BLE"

    public var id: String { rawValue }

    public var sfSymbol: String {
        switch self {
        case .usbDirect: return "cable.connector"
        case .wifi5GHz: return "wifi"
        case .vpnP2p: return "lock.shield.fill"
        case .bleProximity: return "dot.radiowaves.left.and.right"
        }
    }
}

/// Edge placement for Universal Control cursor crossing.
public enum UniversalControlEdge: String, CaseIterable, Identifiable, Codable, Sendable {
    case left = "Left"
    case right = "Right"
    case bottom = "Bottom"

    public var id: String { rawValue }

    public var arrangementEdge: DisplayArrangementEdge {
        switch self {
        case .left: return .left
        case .right: return .right
        case .bottom: return .bottom
        }
    }
}

/// Central macOS coordinator wiring all v3.1.0 modules together for both Menu Bar & 5-View Dashboard Window.
@MainActor
public final class DroidLinkAppState: ObservableObject {
    @Published public var selectedDeviceId: String?
    @Published public var selectedTransportMode: TransportPreferenceMode = .wifi5GHz
    @Published public var rttHistoryMs: [Double] = [4.2, 3.8, 4.5, 3.6, 4.0, 3.7, 3.9]
    @Published public var instantHotspotRequested: Bool = false
    @Published public var qosBandwidthCapMbps: Int = 1000 {
        didSet { bandwidthQos.setManualCapMbps(Double(qosBandwidthCapMbps)) }
    }
    @Published public var finderDriveMounted: Bool = false
    @Published public var extendedDisplayEnabled: Bool = false
    @Published public var webcamBackgroundBlurEnabled: Bool = false
    @Published public var universalControlEdge: UniversalControlEdge = .right
    @Published public var liveDictationActive: Bool = true {
        didSet { liveDictation.isEnabled = liveDictationActive }
    }
    @Published public var biometricConfirmationEnabled: Bool = true
    @Published public var sudoUnlockEnabled: Bool = false {
        didSet {
            if sudoUnlockEnabled {
                biometricAuth.start()
            } else {
                biometricAuth.stop()
            }
        }
    }
    @Published public var lastActionBanner: String?

    public let localDeviceId: String
    public let trustStore: DeviceTrustStore
    public let pairingController: QRPairingController
    public let reconnectEngine: AutoReconnectEngine
    public let notifications: NotificationSyncModule
    public let smsAndCall: SmsAndCallModule
    public let mediaAndRemote: MediaAndRemoteModule
    public let findMyPhone: FindMyPhoneModule
    public let scrcpy: ScrcpyController
    public let clipboard: ClipboardHistoryModule
    public let fileSync: FileAndFolderSyncModule
    public let systemSync: SystemSyncModule
    public let avBridge: VirtualAvBridge
    public let bleProximity: BleProximityEngine
    public let parallelChunkedTransfer: ParallelChunkedTransferEngine
    public let findMyMac: FindMyMacModule
    public let screenshotAutoPush: ScreenshotAutoPushModule
    public let quickNotes: QuickNotesModule
    public let scheduledBackup: ScheduledBackupModule
    public let webCompanion: LocalWebCompanionServer

    // Batch 1–5 v3.1.0 Coordinators
    public let ecoPower: EcoPowerCoordinator
    public let privacyShield: PrivacyShieldManager
    public let offlineQueue: OfflineQueueCoordinator
    public let extensionCircuitBreaker: ExtensionCircuitBreaker
    public let diagnosticsHealth: DiagnosticsAndHealthManager
    public let continuityV3: ContinuityV3Manager
    public let multiNetwork: MultiNetworkTransportManager
    public let zeroAdbMirror: ZeroAdbMirrorReceiver
    public let reverseAudioStreamer: ReverseAudioStreamer
    public let trackpadReceiver: WirelessTrackpadReceiver
    public let proximityAutoLock: ProximityAutoLockManager
    public let wirelessVfs: WirelessVfsClient
    public let quickShareSender: QuickShareSender
    public let onDeviceOcr: OnDeviceOcrEngine
    public let universalControl: UniversalControlManager
    public let sidecarDisplay: SidecarVirtualDisplayManager
    public let macRemoteDesktop: MacRemoteDesktopManager
    public let instantHotspot: InstantHotspotClient
    public let continuityScanner: ContinuityScannerManager
    public let callAudioHelper: CallAudioAndHfpHelper
    public let contextAutomation: ContextAutomationManager
    public let webcamLiveControl: WebcamLiveControlClient
    public let bandwidthQos: BandwidthQosController
    public let liveDictation: LiveDictationReceiver
    public let biometricAuth: BiometricAuthSocketServer
    public let localIpcBridge: LocalIpcBridgeServer
    public let quickTogglesStore: MenuBarQuickTogglesStore
    public let macroDeck: MacroDeckActionExecutor
    public let githubUpdater: GitHubAppUpdater
    private var updaterCancellables: Set<AnyCancellable> = []

    public init(
        localDeviceId: String = UserDefaults.standard.string(forKey: "droidlink.localDeviceId") ?? UUID().uuidString,
        localCertFingerprint: String = "",
        localCertPem: String = ""
    ) {
        self.localDeviceId = localDeviceId
        UserDefaults.standard.set(localDeviceId, forKey: "droidlink.localDeviceId")

        let trustStore = DeviceTrustStore()
        self.trustStore = trustStore

        let pairing = QRPairingController(
            localDeviceId: localDeviceId,
            localCertFingerprint: localCertFingerprint,
            localCertPem: localCertPem,
            trustStore: trustStore
        )
        self.pairingController = pairing

        let engine = AutoReconnectEngine(
            localDeviceId: localDeviceId,
            localCertFingerprint: localCertFingerprint,
            trustStore: trustStore,
            pairingController: pairing
        )
        self.reconnectEngine = engine

        self.notifications = NotificationSyncModule(router: engine)
        self.smsAndCall = SmsAndCallModule(router: engine)
        self.mediaAndRemote = MediaAndRemoteModule(router: engine)
        self.findMyPhone = FindMyPhoneModule(router: engine)
        self.scrcpy = ScrcpyController()
        self.clipboard = ClipboardHistoryModule(router: engine)
        self.fileSync = FileAndFolderSyncModule(router: engine)
        self.systemSync = SystemSyncModule(router: engine)
        self.avBridge = VirtualAvBridge(router: engine)
        self.bleProximity = BleProximityEngine(router: engine)
        self.parallelChunkedTransfer = ParallelChunkedTransferEngine(router: engine)
        self.findMyMac = FindMyMacModule(router: engine)
        self.screenshotAutoPush = ScreenshotAutoPushModule(router: engine)
        self.quickNotes = QuickNotesModule(router: engine)
        self.scheduledBackup = ScheduledBackupModule(router: engine)

        self.ecoPower = EcoPowerCoordinator(router: engine, observeSystemEvents: false)
        self.privacyShield = PrivacyShieldManager(router: engine)
        self.offlineQueue = OfflineQueueCoordinator()
        let breaker = ExtensionCircuitBreaker()
        self.extensionCircuitBreaker = breaker
        self.diagnosticsHealth = DiagnosticsAndHealthManager(router: engine, circuitBreaker: breaker)
        self.continuityV3 = ContinuityV3Manager(router: engine)
        self.multiNetwork = MultiNetworkTransportManager(router: engine)
        self.zeroAdbMirror = ZeroAdbMirrorReceiver(router: engine)
        self.reverseAudioStreamer = ReverseAudioStreamer(router: engine)
        self.trackpadReceiver = WirelessTrackpadReceiver(router: engine)
        self.proximityAutoLock = ProximityAutoLockManager(router: engine)
        self.wirelessVfs = WirelessVfsClient(router: engine)
        self.quickShareSender = QuickShareSender()
        self.onDeviceOcr = OnDeviceOcrEngine(router: engine)
        self.universalControl = UniversalControlManager(router: engine, arrangedEdge: .right)
        self.sidecarDisplay = SidecarVirtualDisplayManager(router: engine)
        self.macRemoteDesktop = MacRemoteDesktopManager(router: engine, trustStore: trustStore)
        self.instantHotspot = InstantHotspotClient(router: engine)
        self.continuityScanner = ContinuityScannerManager(router: engine)
        self.callAudioHelper = CallAudioAndHfpHelper(router: engine)
        self.contextAutomation = ContextAutomationManager(router: engine)
        self.webcamLiveControl = WebcamLiveControlClient(router: engine)
        self.bandwidthQos = BandwidthQosController()
        self.liveDictation = LiveDictationReceiver()
        self.biometricAuth = BiometricAuthSocketServer(router: engine)
        self.localIpcBridge = LocalIpcBridgeServer(router: engine)
        self.quickTogglesStore = MenuBarQuickTogglesStore()
        self.macroDeck = MacroDeckActionExecutor(router: engine)

        let shield = self.privacyShield
        self.githubUpdater = GitHubAppUpdater(
            currentVersion: AppState.appVersion,
            lanOnlyStrictModeProvider: { [weak shield] in
                shield?.isLanOnlyStrictModeActive ?? false
            },
            onAuditEvent: { [weak shield] category, summary in
                shield?.recordAudit(category: category, summary: summary)
            }
        )
        self.multiNetwork.lanOnlyStrictModeProvider = { [weak shield] in
            shield?.isLanOnlyStrictModeActive ?? false
        }

        self.webCompanion = LocalWebCompanionServer(
            clipboardModule: clipboard,
            fileSyncModule: fileSync,
            quickNotesModule: quickNotes,
            mediaModule: mediaAndRemote,
            androidDevicesProvider: {
                trustStore.pairedDevices.map(\.deviceId)
            }
        )

        self.privacyShield.$lanOnlyStrictMode
            .removeDuplicates()
            .sink { [weak self] enabled in
                self?.githubUpdater.onStrictModeChanged(enabled)
            }
            .store(in: &self.updaterCancellables)

        self.clipboard.privacyShield = privacyShield
        self.reconnectEngine.$connectionStates
            .sink { [weak self] _ in
                guard let self else { return }
                let connected = self.continuityConnected
                self.clipboard.isConnected = connected
                if connected {
                    self.clipboard.startMonitoring()
                } else {
                    self.clipboard.stopMonitoring()
                }
            }
            .store(in: &self.updaterCancellables)

        self.continuityV3.offlineQueue = offlineQueue
        self.continuityV3.isConnectedProvider = { [weak self] in
            MainActor.assumeIsolated { self?.continuityConnected ?? false }
        }
        self.privacyShield.onMirrorBlackoutChanged = { [weak self] blackout, blur in
            self?.zeroAdbMirror.applyPrivacyShield(blackout: blackout, blur: blur)
        }
        self.diagnosticsHealth.telemetryContextProvider = { [weak self] in
            guard let self else {
                return (0, EcoPowerState.activeSession.rawValue, EcoPowerProfile.balancedAuto.rawValue, false, 0, false, true)
            }
            return (
                self.trustStore.pairedDevices.count,
                self.ecoPower.currentState.rawValue,
                self.ecoPower.selectedProfile.rawValue,
                self.bleProximity.isBleRunning,
                self.offlineQueue.pendingCount,
                self.privacyShield.lanOnlyStrictMode,
                self.privacyShield.auditChainValid
            )
        }

        self.clipboard.onServeLocalFileHandle = { [weak self] fileURL, targetDeviceId, transferId in
            guard let self else { return }
            let peer = self.trustStore.device(for: targetDeviceId)
            let host = peer?.lastKnownIp ?? ""
            if !host.isEmpty {
                _ = self.parallelChunkedTransfer.sendFile(
                    url: fileURL,
                    peerDeviceId: targetDeviceId,
                    peerName: peer?.deviceName ?? "Android",
                    peerHost: host,
                    existingTransferId: transferId
                )
            } else {
                self.fileSync.sendFiles([fileURL], toDeviceId: targetDeviceId)
            }
        }

        self.screenshotAutoPush.onExtractText = { [weak self] record in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let res = await self.onDeviceOcr.extractText(fromFileURL: record.cachedFileURL, copyToClipboard: true),
                   !res.fullText.isEmpty {
                    self.lastActionBanner = "Live Text OCR copied (\(res.fullText.count) chars)"
                }
            }
        }

        [
            notifications as DroidLinkFeatureModule,
            smsAndCall,
            mediaAndRemote,
            findMyPhone,
            clipboard,
            fileSync,
            systemSync,
            avBridge,
            bleProximity,
            parallelChunkedTransfer,
            findMyMac,
            screenshotAutoPush,
            quickNotes,
            scheduledBackup,
            ecoPower,
            privacyShield,
            diagnosticsHealth,
            continuityV3,
            multiNetwork,
            zeroAdbMirror,
            reverseAudioStreamer,
            trackpadReceiver,
            proximityAutoLock,
            wirelessVfs,
            onDeviceOcr,
            universalControl,
            sidecarDisplay,
            macRemoteDesktop,
            instantHotspot,
            continuityScanner,
            callAudioHelper,
            contextAutomation,
            webcamLiveControl,
            liveDictation,
            biometricAuth,
            localIpcBridge,
            macroDeck
        ].forEach { engine.register(module: $0) }

        self.macroDeck.onToggleVirtualCam = { [weak self] in
            guard let self else { return false }
            if self.avBridge.isStreaming {
                self.avBridge.stopStream(deviceId: self.effectiveDeviceId)
                return false
            } else if let devId = self.effectiveDeviceId {
                self.avBridge.startStream(deviceId: devId)
                return true
            }
            return false
        }
        self.macroDeck.onMediaCommand = { [weak self] command in
            guard let self else { return false }
            switch command {
            case "play_pause": self.mediaAndRemote.togglePlayPause(deviceId: self.effectiveDeviceId)
            default: self.mediaAndRemote.sendMediaCommand(deviceId: self.effectiveDeviceId, command: command)
            }
            return true
        }
        self.macroDeck.onScreenshotCaptured = { [weak self] fileURL, targetId in
            self?.sendOrQueueFiles([fileURL], deviceId: targetId)
        }

        self.universalControl.targetDeviceIdProvider = { [weak self] in
            self?.effectiveDeviceId
        }
        self.universalControl.onCrossEdgeClipboardHandoff = { [weak self] enteringRemote in
            guard let self, enteringRemote else { return }
            if let text = NSPasteboard.general.string(forType: .string), !text.isEmpty {
                let entry = ClipboardPushPayload(mimeType: "text/plain", text: text, sourceApp: "Universal Control")
                self.clipboard.copyItemToMacClipboard(entry, alsoPushToPhone: true)
            }
        }
        self.sidecarDisplay.targetDeviceIdProvider = { [weak self] in
            self?.effectiveDeviceId
        }
        self.macRemoteDesktop.targetDeviceIdProvider = { [weak self] in
            self?.effectiveDeviceId
        }
        self.macRemoteDesktop.lanOnlyStrictModeProvider = { [weak shield] in
            shield?.isLanOnlyStrictModeActive ?? false
        }
        self.macRemoteDesktop.onAuditEvent = { [weak self] category, summary, peerId in
            self?.privacyShield.recordAudit(category: category, summary: summary, peerDeviceId: peerId)
        }
        self.macRemoteDesktop.onActiveStateChanged = { [weak self] active in
            guard let self else { return }
            self.ecoPower.updateActiveStreamOrTransfer(active)
            self.bandwidthQos.setScreenMirrorActive(active || self.zeroAdbMirror.isStreaming)
        }
        self.macRemoteDesktop.onReverseAudioRequested = { [weak self] requested, peerId in
            guard let self else { return }
            if requested {
                let targetId = peerId ?? self.effectiveDeviceId
                let host = targetId.flatMap { self.trustStore.device(for: $0)?.lastKnownIp } ?? self.effectiveDevice?.lastKnownIp ?? ""
                guard !host.isEmpty else { return }
                Task { @MainActor [weak self] in
                    await self?.reverseAudioStreamer.startStreaming(targetHost: host, peerDeviceId: targetId)
                }
            } else if self.reverseAudioStreamer.isStreaming {
                self.reverseAudioStreamer.stopStreaming(notifyPeer: true)
            }
        }
        self.continuityScanner.onSendFileForMarkup = { [weak self] fileURL, targetId in
            self?.sendOrQueueFiles([fileURL], deviceId: targetId)
        }
        self.contextAutomation.targetDeviceIdProvider = { [weak self] in
            self?.effectiveDeviceId
        }
        self.contextAutomation.isReverseAudioStreamingProvider = { [weak self] in
            self?.reverseAudioStreamer.isStreaming ?? false
        }
        self.contextAutomation.onSetReverseAudioPausedForCall = { [weak self] paused in
            self?.reverseAudioStreamer.setMuted(paused)
        }
        self.parallelChunkedTransfer.bandwidthQos = bandwidthQos
        self.avBridge.webcamLiveControl = webcamLiveControl
        self.webcamLiveControl.targetDeviceIdProvider = { [weak self] in
            self?.effectiveDeviceId
        }
        self.webcamLiveControl.onSnapshotChanged = { [weak self] snap in
            self?.webcamBackgroundBlurEnabled = snap.backgroundBlurEnabled
        }
        self.avBridge.onStreamingStateChanged = { [weak self] streaming in
            self?.bandwidthQos.setWebcamStreamActive(streaming)
        }
        self.zeroAdbMirror.localHostForPeerProvider = { [weak self] in
            guard let self else { return nil }
            if self.selectedTransportMode == .usbDirect {
                return "127.0.0.1"
            }
            let peerHost = self.effectiveDevice?.lastKnownIp ?? ""
            let localAddrs = MacNetwork.localLANIPv4Addresses()
            if !peerHost.isEmpty {
                let peerParts = peerHost.split(separator: ".")
                if peerParts.count == 4 {
                    let prefix = "\(peerParts[0]).\(peerParts[1]).\(peerParts[2])."
                    if let matched = localAddrs.first(where: { $0.hasPrefix(prefix) }) {
                        return matched
                    }
                }
            }
            return localAddrs.first
        }
        self.zeroAdbMirror.onStreamingStateChanged = { [weak self] streaming in
            self?.bandwidthQos.setScreenMirrorActive(streaming)
        }
        self.contextAutomation.onConferenceStateChanged = { [weak self] state in
            self?.bandwidthQos.setConferenceCallActive(state.isInConference, appName: state.appName)
        }
        self.smsAndCall.onCallStateChanged = { [weak self] devId, call in
            guard let self else { return }
            _ = self.contextAutomation.handlePhoneCallState(callId: call.callId, state: call.state)
            let isCallEnded = call.state == "idle" || call.state == "disconnected"
            self.bandwidthQos.setPhoneCallActive(!isCallEnded)
            if isCallEnded {
                self.callAudioHelper.resetForCallEnded()
                ActiveCallHudPanelController.shared.dismiss()
            } else {
                ActiveCallHudPanelController.shared.present(
                    smsAndCall: self.smsAndCall,
                    audioHelper: self.callAudioHelper,
                    deviceId: devId,
                    peerName: self.trustStore.device(for: devId)?.deviceName ?? "Android Phone"
                )
            }
        }

        self.biometricAuth.targetDeviceIdProvider = { [weak self] in
            self?.effectiveDeviceId
        }
        self.biometricAuth.peerCertificateProvider = { [weak self] devId in
            guard let self, let rec = self.trustStore.device(for: devId),
                  let der = BiometricAuthCrypto.parseCertificateDER(fromPEM: rec.certPem) else {
                return nil
            }
            return BiometricAuthSocketServer.PeerCertificateMaterial(
                deviceId: rec.deviceId,
                certificateDER: der,
                sha256Fingerprint: rec.certFingerprint
            )
        }
        self.biometricAuth.proximitySnapshotProvider = { [weak self] maxAgeMs in
            self?.proximityAutoLock.recentProximitySnapshot(maxAgeMs: maxAgeMs)
        }
        self.biometricAuth.onAuditEvent = { [weak self] category, summary, peerId in
            self?.privacyShield.recordAudit(category: category, summary: summary, peerDeviceId: peerId)
        }
        self.localIpcBridge.serviceProvider = self
        if LocalIpcActionRouter.shared.provider == nil {
            LocalIpcActionRouter.shared.provider = self
        }

        self.selectedDeviceId = trustStore.pairedDevices.first?.deviceId
        _ = self.diagnosticsHealth.refreshPermissionHealth()
    }

    public func startServices() {
        reconnectEngine.start()
        fileSync.startFileServer()
        parallelChunkedTransfer.startServer()
        wirelessVfs.startFileProviderCommandBridge()
        quickShareSender.startDiscovery()
        bleProximity.start()
        clipboard.startMonitoring()
        systemSync.startMonitoring()
        webCompanion.start()
        localIpcBridge.start()
        trackpadReceiver.start()
        zeroAdbMirror.startServerIfNeeded()
        if sudoUnlockEnabled {
            biometricAuth.start()
        }
        contextAutomation.startObservingConferenceApps()
        instantHotspot.refreshWifiReachability()
        multiNetwork.refreshLocalInterfaces(publishToPeer: true)
        _ = diagnosticsHealth.refreshPermissionHealth()
        githubUpdater.onAppForegrounded()
    }

    public var effectiveDeviceId: String? {
        selectedDeviceId ?? reconnectEngine.activeDeviceId ?? trustStore.pairedDevices.first?.deviceId
    }

    public var effectiveDevice: PairedDeviceRecord? {
        guard let id = effectiveDeviceId else { return nil }
        return trustStore.device(for: id)
    }

    public var activeContinuityPeerName: String? {
        effectiveDevice?.deviceName
    }

    public var continuityConnected: Bool {
        transportPillText(for: effectiveDeviceId).isConnected
    }

    public var currentRttMs: Double {
        diagnosticsHealth.liveRttMs ?? rttHistoryMs.last ?? 4.0
    }

    public func recordRttSample(_ ms: Double) {
        let clamped = max(0.5, min(999.0, ms))
        rttHistoryMs.append(clamped)
        if rttHistoryMs.count > 24 {
            rttHistoryMs.removeFirst(rttHistoryMs.count - 24)
        }
        diagnosticsHealth.updateLiveTelemetry(
            transportMode: selectedTransportMode.rawValue,
            rttMs: clamped
        )
    }

    public func selectTransportMode(_ mode: TransportPreferenceMode) {
        selectedTransportMode = mode
        multiNetwork.refreshLocalInterfaces(publishToPeer: true)
        if mode == .vpnP2p && privacyShield.allowsExternalP2pProbing {
            multiNetwork.probeStunAndSignalP2p()
        }
        diagnosticsHealth.updateLiveTelemetry(transportMode: mode.rawValue, rttMs: currentRttMs)
        lastActionBanner = "Preferred transport set to \(mode.rawValue)"
    }

    public func toggleInstantHotspot() {
        let targetId = effectiveDeviceId
        let peerName = activeContinuityPeerName ?? "Phone"
        if instantHotspotRequested {
            instantHotspotRequested = false
            instantHotspot.disconnectHotspot(deviceId: targetId)
            lastActionBanner = "Instant Hotspot standby"
        } else {
            instantHotspotRequested = true
            instantHotspot.requestConnectToHotspot(deviceId: targetId, peerName: peerName, prefer5Ghz: true)
            multiNetwork.refreshLocalInterfaces(publishToPeer: true)
            lastActionBanner = "Connecting to \(peerName) Hotspot…"
        }
    }

    public func triggerDocumentScanFromPhone() {
        let targetId = effectiveDeviceId
        _ = continuityScanner.triggerDocumentScan(deviceId: targetId, outputFormat: "pdf")
        lastActionBanner = "Scan Document opened on \(activeContinuityPeerName ?? "Phone")"
    }

    public func openNativeFilePicker(forDeviceId deviceId: String?) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        if panel.runModal() == .OK, !panel.urls.isEmpty {
            sendOrQueueFiles(panel.urls, deviceId: deviceId)
        }
    }

    public func sendOrQueueFiles(_ urls: [URL], deviceId: String?) {
        guard !urls.isEmpty else { return }
        let targetId = deviceId ?? effectiveDeviceId ?? "default_peer"
        let apkURLs = urls.filter { $0.pathExtension.lowercased() == "apk" }
        let regularURLs = urls.filter { $0.pathExtension.lowercased() != "apk" }

        if continuityConnected, !targetId.isEmpty {
            if !regularURLs.isEmpty {
                fileSync.sendFiles(regularURLs, toDeviceId: targetId)
            }
            let peer = trustStore.device(for: targetId)
            let host = peer?.lastKnownIp ?? ""
            for apkURL in apkURLs {
                let transferId: String
                if !host.isEmpty {
                    transferId = parallelChunkedTransfer.sendFile(
                        url: apkURL,
                        peerDeviceId: targetId,
                        peerName: peer?.deviceName ?? "Android",
                        peerHost: host
                    )
                } else {
                    transferId = UUID().uuidString
                    fileSync.sendFiles([apkURL], toDeviceId: targetId, batchId: transferId)
                }
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if let req = await self.fileSync.buildApkInstallRequest(fileURL: apkURL, transferId: transferId) {
                        await self.fileSync.sendApkInstallRequest(req, toDeviceId: targetId)
                    }
                }
            }
            lastActionBanner = !apkURLs.isEmpty
                ? "Streaming \(apkURLs.count) .apk package(s) for Zero-ADB install"
                : "Sending \(urls.count) item(s) via mTLS transfer"
        } else {
            var queued = 0
            for url in urls {
                if (try? offlineQueue.enqueueFile(url: url, peerDeviceId: targetId)) != nil {
                    queued += 1
                }
            }
            lastActionBanner = queued > 0
                ? "Peer offline — queued \(queued) file(s) with SHA-256 verification"
                : "Unable to queue selected items"
        }
    }

    public func revokeActiveSession() {
        guard let deviceId = effectiveDeviceId else { return }
        privacyShield.recordSessionRevocation(deviceId: deviceId, reason: "Revoked from Security & Health")
        trustStore.unpair(deviceId: deviceId)
        selectedDeviceId = trustStore.pairedDevices.first?.deviceId
        lastActionBanner = "Session revoked and certificate pin removed"
    }

    @discardableResult
    public func launchSingleAppMirror(packageName: String, deviceId: String? = nil) -> Bool {
        let targetId = deviceId ?? effectiveDeviceId
        guard LocalIpcAllowlistValidator.isValidAndroidPackageName(packageName) else { return false }
        lastActionBanner = "Single-App Mirror requested for \(packageName)"
        zeroAdbMirror.startServerIfNeeded()
        return localIpcBridge.sendSingleAppMirrorLaunch(
            packageName: packageName,
            toDeviceId: targetId,
            fps: zeroAdbMirror.targetFps,
            bitrateBps: zeroAdbMirror.bitrateBps
        )
    }

    public func transportPillText(for deviceId: String?) -> (label: String, isConnected: Bool, isUsb: Bool) {
        guard let id = deviceId, let state = reconnectEngine.connectionStates[id] else {
            return ("Offline", false, false)
        }
        switch state {
        case .connected(_, let transport):
            return (transport == "usb" ? "USB Direct" : "5 GHz Wi-Fi", true, transport == "usb")
        case .probing, .handshaking:
            return ("Reconnecting…", false, false)
        case .repairRequired:
            return ("Re-Pair Needed", false, false)
        case .disconnected:
            return ("Searching…", false, false)
        }
    }
}

extension DroidLinkAppState: LocalIpcServiceProvider {
    public func currentStatusSnapshot() -> LocalIpcStatusSnapshot {
        let pill = transportPillText(for: effectiveDeviceId)
        return LocalIpcStatusSnapshot(
            version: AppState.appVersion,
            connected: pill.isConnected,
            peerName: activeContinuityPeerName,
            peerDeviceId: effectiveDeviceId,
            transport: pill.label,
            mirrorActive: zeroAdbMirror.isStreaming || localIpcBridge.activeSingleAppMirror != nil,
            singleAppPackage: localIpcBridge.activeSingleAppMirror?.packageName
        )
    }

    public func searchContacts(query: String) -> [LocalIpcContactRecord] {
        let devId = effectiveDeviceId ?? ""
        let lowered = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var seen = Set<String>()
        var results: [LocalIpcContactRecord] = []

        for entry in smsAndCall.callHistoryByDevice[devId] ?? [] {
            guard seen.insert(entry.phoneNumber).inserted else { continue }
            let name = (entry.contactName?.isEmpty == false) ? entry.contactName! : entry.phoneNumber
            if lowered.isEmpty || name.lowercased().contains(lowered) || entry.phoneNumber.lowercased().contains(lowered) {
                results.append(LocalIpcContactRecord(name: name, phoneNumber: entry.phoneNumber))
            }
        }
        for thread in smsAndCall.threadsByDevice[devId] ?? [] {
            let addr = thread.addresses.first ?? thread.threadId
            guard seen.insert(addr).inserted else { continue }
            let name = (thread.contactName?.isEmpty == false) ? thread.contactName! : addr
            if lowered.isEmpty || name.lowercased().contains(lowered) || addr.lowercased().contains(lowered) || thread.snippet.lowercased().contains(lowered) {
                results.append(LocalIpcContactRecord(name: name, phoneNumber: addr, snippet: thread.snippet))
            }
        }
        return results
    }

    public func recentClipboardItems(limit: Int) -> [LocalIpcClipboardRecord] {
        clipboard.history.prefix(max(1, limit)).compactMap { item in
            let preview = (item.text ?? "[Image/File]").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !preview.isEmpty else { return nil }
            return LocalIpcClipboardRecord(entryId: item.entryId, preview: preview, mimeType: item.mimeType)
        }
    }

    public func installedAndroidApps(query: String?) -> [LocalIpcAppRecord] {
        let devId = effectiveDeviceId ?? ""
        let lowered = query?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        return (notifications.installedAppsByDevice[devId] ?? []).compactMap { app in
            if !lowered.isEmpty && !app.appName.lowercased().contains(lowered) && !app.packageName.lowercased().contains(lowered) {
                return nil
            }
            return LocalIpcAppRecord(packageName: app.packageName, appName: app.appName)
        }
    }

    public func placeCall(phoneNumber: String) -> Bool {
        smsAndCall.dial(deviceId: effectiveDeviceId, phoneNumber: phoneNumber, confirmed: true)
        return true
    }

    public func sendSms(phoneNumber: String, body: String) -> Bool {
        smsAndCall.sendSms(deviceId: effectiveDeviceId, address: phoneNumber, body: body)
        return true
    }

    public func sendLocalFile(url: URL) -> Bool {
        sendOrQueueFiles([url], deviceId: effectiveDeviceId)
        return true
    }

    public func launchMirror(appPackage: String?) -> Bool {
        if let pkg = appPackage, !pkg.isEmpty {
            return launchSingleAppMirror(packageName: pkg, deviceId: effectiveDeviceId)
        }
        zeroAdbMirror.startMirrorSession(deviceId: effectiveDeviceId)
        return true
    }

    public func performQuickAction(_ action: LocalIpcQuickAction) -> String {
        switch action {
        case .lockMac:
            MacScreenLockExecutor.lockScreenNow()
            return "Mac screen locked."
        case .ringPhone:
            findMyPhone.ringPhone(deviceId: effectiveDeviceId)
            return "Ringing paired Android phone."
        case .scanDocument:
            triggerDocumentScanFromPhone()
            return "Document Scanner launched on Android."
        case .toggleBlackout:
            let next = !privacyShield.mirrorPrivacyBlackoutActive
            privacyShield.setMirrorPrivacyBlackout(enabled: next, blurLocally: true, deviceId: effectiveDeviceId)
            return next ? "Mirroring Privacy Blackout enabled." : "Mirroring Privacy Blackout disabled."
        case .sendClipboard:
            if let text = NSPasteboard.general.string(forType: .string), !text.isEmpty {
                let payload = ClipboardPushPayload(mimeType: "text/plain", text: text, sourceApp: "DroidLink IPC")
                clipboard.copyItemToMacClipboard(payload, alsoPushToPhone: true)
                return "Pushed Mac clipboard to Android."
            }
            return "Mac clipboard is empty."
        case .toggleHotspot:
            toggleInstantHotspot()
            return instantHotspotRequested ? "Instant Hotspot requested." : "Instant Hotspot standby."
        case .refreshApps:
            notifications.requestInstalledApps(fromDeviceId: effectiveDeviceId, includeIcons: false)
            return "Refreshing installed Android app list."
        }
    }
}

/// Compact Apple Continuity Menu Bar Popover (v3.1.0 Obsidian-Slate / Alabaster).
/// Features live status, drag-and-drop AirDrop/.apk dropzone, Instant Hotspot button,
/// AV/continuity toggles, Offline Queue badge, and Command Palette shortcut.
public struct MenuBarPopoverView: View {
    @ObservedObject private var appState: DroidLinkAppState
    @ObservedObject private var trustStore: DeviceTrustStore
    @ObservedObject private var reconnectEngine: AutoReconnectEngine
    @ObservedObject private var systemSync: SystemSyncModule
    @ObservedObject private var findMyPhone: FindMyPhoneModule
    @ObservedObject private var scrcpy: ScrcpyController
    @ObservedObject private var ecoPower: EcoPowerCoordinator
    @ObservedObject private var offlineQueue: OfflineQueueCoordinator
    @ObservedObject private var instantHotspot: InstantHotspotClient
    @ObservedObject private var quickTogglesStore: MenuBarQuickTogglesStore
    @ObservedObject private var githubUpdater: GitHubAppUpdater
    @ObservedObject private var themeSettings = ContinuityThemeSettings.shared

    private let onOpenDashboard: (DashboardSection?) -> Void
    private let onOpenCommandPalette: () -> Void

    @State private var isDropTargeted: Bool = false
    @State private var isCustomizingQuickToggles: Bool = false

    public init(
        appState: DroidLinkAppState,
        onOpenDashboard: @escaping (DashboardSection?) -> Void = { _ in },
        onOpenCommandPalette: @escaping () -> Void = {}
    ) {
        self.appState = appState
        self.trustStore = appState.trustStore
        self.reconnectEngine = appState.reconnectEngine
        self.systemSync = appState.systemSync
        self.findMyPhone = appState.findMyPhone
        self.scrcpy = appState.scrcpy
        self.ecoPower = appState.ecoPower
        self.offlineQueue = appState.offlineQueue
        self.instantHotspot = appState.instantHotspot
        self.quickTogglesStore = appState.quickTogglesStore
        self.githubUpdater = appState.githubUpdater
        self.onOpenDashboard = onOpenDashboard
        self.onOpenCommandPalette = onOpenCommandPalette
    }

    public var body: some View {
        let deviceId = appState.effectiveDeviceId
        let device = appState.effectiveDevice
        let pill = appState.transportPillText(for: deviceId)
        let battery = deviceId.flatMap { systemSync.phoneBatteryByDevice[$0] }
        let isRinging = deviceId.flatMap { findMyPhone.statusByDevice[$0]?.ringing } ?? false

        VStack(spacing: 12) {
            // Header: Device Switcher, Live Battery Ring, Transport & Eco Badge
            HStack(spacing: 11) {
                batteryRingView(battery: battery)

                VStack(alignment: .leading, spacing: 4) {
                    if trustStore.pairedDevices.count > 1 {
                        Menu {
                            ForEach(trustStore.pairedDevices) { dev in
                                Button {
                                    appState.selectedDeviceId = dev.deviceId
                                } label: {
                                    Text(dev.deviceName)
                                }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Text(device?.deviceName ?? "No Device Paired")
                                    .font(.system(size: 13.5, weight: .semibold))
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                    } else {
                        Text(device?.deviceName ?? "No Device Paired")
                            .font(.system(size: 13.5, weight: .semibold))
                            .lineLimit(1)
                    }

                    HStack(spacing: 6) {
                        ContinuityStatusPill(
                            title: pill.label,
                            tint: pill.isConnected ? ContinuityTheme.emerald : ContinuityTheme.amber,
                            pulsed: pill.isConnected
                        )
                        if offlineQueue.pendingCount > 0 {
                            ContinuityStatusPill(
                                title: "\(offlineQueue.pendingCount) Q",
                                symbol: "tray.full.fill",
                                tint: ContinuityTheme.amber
                            )
                        }
                        Text("\(Int(appState.currentRttMs.rounded()))ms")
                            .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer()

                Button {
                    onOpenCommandPalette()
                } label: {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 12, weight: .semibold))
                        .padding(7)
                        .background(Circle().fill(ContinuityTheme.elevatedSurface))
                        .overlay(Circle().strokeBorder(ContinuityTheme.hairlineBorder, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .help("Command Palette (⌘K)")
                .accessibilityLabel("Open Command Palette")

                Button {
                    onOpenDashboard(.overview)
                } label: {
                    Image(systemName: "macwindow")
                        .font(.system(size: 12, weight: .semibold))
                        .padding(7)
                        .background(Circle().fill(ContinuityTheme.elevatedSurface))
                        .overlay(Circle().strokeBorder(ContinuityTheme.hairlineBorder, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .help("Open 5-View Dashboard")
                .accessibilityLabel("Open DroidLink Dashboard")
            }

            MacUpdateAvailableBanner(updater: githubUpdater, compact: true)

            // Drag-and-Drop AirDrop + .apk Dropzone
            VStack(spacing: 4) {
                HStack(spacing: 6) {
                    Image(systemName: isDropTargeted ? "arrow.down.circle.fill" : "arrow.up.doc.on.clipboard")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(isDropTargeted ? ContinuityTheme.skyBlue : ContinuityTheme.emerald)
                    Text(isDropTargeted ? "Drop to Send to \(device?.deviceName ?? "Phone")" : "Drop Files, Folders, or .apk")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(isDropTargeted ? ContinuityTheme.skyBlue : .primary)
                }
                Text("6-stream mTLS SHA-256 · Queues automatically when offline")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 11)
            .padding(.horizontal, 10)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(isDropTargeted ? ContinuityTheme.skyBlue.opacity(0.14) : ContinuityTheme.elevatedSurface.opacity(0.8))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        isDropTargeted ? ContinuityTheme.skyBlue : ContinuityTheme.hairlineBorder,
                        style: StrokeStyle(lineWidth: isDropTargeted ? 1.5 : 1, dash: [5, 3])
                    )
            )
            .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
                handleFileDrop(providers: providers, deviceId: deviceId)
            }
            .accessibilityLabel("Drag and drop files, folders, or APK installers to send to your phone")

            // [FEAT-6] 1-Click BLE Instant Hotspot + Continuity Toggles Row
            VStack(spacing: 6) {
                HStack(spacing: 8) {
                    let peerHotspot = deviceId.flatMap { instantHotspot.peerStatusByDevice[$0] }
                    let hotspotTitle = instantHotspot.shouldShowConnectPrompt(for: deviceId)
                        ? instantHotspot.connectButtonTitle(for: deviceId, fallbackName: device?.deviceName)
                        : (appState.instantHotspotRequested ? "Hotspot Active" : "Instant Hotspot")
                    Button {
                        appState.toggleInstantHotspot()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "personalhotspot")
                                .foregroundStyle(appState.instantHotspotRequested ? ContinuityTheme.emerald : ContinuityTheme.skyBlue)
                            Text(hotspotTitle)
                                .font(.system(size: 11.5, weight: .semibold))
                                .lineLimit(1)
                            if let peerHotspot {
                                Text("\(peerHotspot.networkType.displayBadge) \(peerHotspot.batteryPercent)%")
                                    .font(.system(size: 9.5, weight: .bold))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1.5)
                                    .background(Capsule().fill(ContinuityTheme.skyBlue.opacity(0.18)))
                                    .foregroundStyle(ContinuityTheme.skyBlue)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .padding(.horizontal, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(appState.instantHotspotRequested ? ContinuityTheme.emerald.opacity(0.15) : ContinuityTheme.elevatedSurface)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(
                                    appState.instantHotspotRequested ? ContinuityTheme.emerald.opacity(0.5) : ContinuityTheme.hairlineBorder,
                                    lineWidth: 1
                                )
                        )
                    }
                    .buttonStyle(.plain)

                    Button {
                        appState.triggerDocumentScanFromPhone()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "doc.viewfinder.fill")
                                .foregroundStyle(ContinuityTheme.skyBlue)
                            Text("Scan")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(ContinuityTheme.elevatedSurface))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(ContinuityTheme.hairlineBorder, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .help("Scan Document from Phone")
                    .accessibilityLabel("Scan Document from Phone")
                }

                if let hotspotErr = instantHotspot.lastError, !hotspotErr.isEmpty {
                    Text(hotspotErr)
                        .font(.system(size: 10))
                        .foregroundStyle(ContinuityTheme.amber)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .lineLimit(2)
                }
            }

            // [FEAT-13] Customizable Menu Bar Quick Toggles
            VStack(spacing: 6) {
                HStack {
                    Text("Quick Toggles")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(ContinuityTheme.subtleText)
                    Spacer()
                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            isCustomizingQuickToggles.toggle()
                        }
                    } label: {
                        Label(
                            isCustomizingQuickToggles ? "Done" : "Customize",
                            systemImage: isCustomizingQuickToggles ? "checkmark" : "slider.horizontal.3"
                        )
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(ContinuityTheme.skyBlue)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Customize Menu Bar Quick Toggles")
                }

                if isCustomizingQuickToggles {
                    MenuBarQuickTogglesCustomizeView(store: quickTogglesStore) {
                        isCustomizingQuickToggles = false
                    }
                } else {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                        ForEach(quickTogglesStore.visibleEntries) { entry in
                            configuredQuickToggleTile(kind: entry.kind, deviceId: deviceId, device: device, isRinging: isRinging)
                        }
                    }
                }
            }

            if let banner = appState.lastActionBanner {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.caption2)
                        .foregroundStyle(ContinuityTheme.emerald)
                    Text(banner)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer()
                }
            }

            Divider().opacity(0.45)

            HStack {
                Button("Dashboard") {
                    onOpenDashboard(.overview)
                }
                .buttonStyle(.plain)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(ContinuityTheme.skyBlue)

                Text("·").foregroundStyle(.quaternary)

                Button("⌘K") {
                    onOpenCommandPalette()
                }
                .buttonStyle(.plain)
                .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(.secondary)

                Spacer()

                Button {
                    themeSettings.toggleObsidianAlabaster()
                } label: {
                    Image(systemName: themeSettings.appearanceMode.sfSymbol)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Toggle Obsidian Dark / Alabaster Light")

                Button("Reconnect") {
                    reconnectEngine.triggerImmediateReconnectAll()
                }
                .buttonStyle(.plain)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(width: 348)
        .background(ContinuityTheme.canvas.opacity(0.95))
        .preferredColorScheme(themeSettings.appearanceMode.preferredColorScheme)
    }

    @ViewBuilder
    private func batteryRingView(battery: BatteryStatusPayload?) -> some View {
        let pct = Double(battery?.levelPercent ?? 0) / 100.0
        let ringColor: Color = {
            guard let b = battery else { return .secondary }
            if b.isCharging { return ContinuityTheme.emerald }
            return b.levelPercent <= 20 ? ContinuityTheme.crimson : ContinuityTheme.skyBlue
        }()

        ZStack {
            Circle()
                .stroke(ContinuityTheme.hairlineBorder, lineWidth: 3.5)
            Circle()
                .trim(from: 0, to: CGFloat(max(0.02, pct)))
                .stroke(ringColor, style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
                .rotationEffect(.degrees(-90))

            VStack(spacing: 0) {
                if battery?.isCharging == true {
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 8))
                        .foregroundStyle(ContinuityTheme.emerald)
                }
                Text(battery != nil ? "\(battery!.levelPercent)" : "--")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .monospacedDigit()
            }
        }
        .frame(width: 40, height: 40)
        .accessibilityLabel(battery.map { "Phone battery \($0.levelPercent) percent" } ?? "Phone battery unavailable")
    }

    @ViewBuilder
    private func configuredQuickToggleTile(
        kind: MenuBarQuickToggleKind,
        deviceId: String?,
        device: PairedDeviceRecord?,
        isRinging: Bool
    ) -> some View {
        switch kind {
        case .clipboardPush:
            quickActionTile(
                title: "Clipboard Push",
                subtitle: "Mac → Phone",
                icon: kind.symbolName,
                tint: ContinuityTheme.skyBlue
            ) {
                if let text = NSPasteboard.general.string(forType: .string), !text.isEmpty {
                    let entry = ClipboardPushPayload(mimeType: "text/plain", text: text, sourceApp: "Menu Bar")
                    appState.clipboard.copyItemToMacClipboard(entry, alsoPushToPhone: true)
                    appState.lastActionBanner = "Pushed Mac clipboard to phone"
                } else {
                    appState.lastActionBanner = "Mac clipboard is empty"
                }
            }

        case .dndSync:
            let phoneDnd = deviceId.flatMap { systemSync.phoneDndByDevice[$0]?.enabled } ?? false
            quickActionTile(
                title: phoneDnd ? "DND Active" : "DND Sync",
                subtitle: phoneDnd ? "Tap to disable" : "Sync Focus",
                icon: kind.symbolName,
                tint: phoneDnd ? ContinuityTheme.violet : ContinuityTheme.skyBlue
            ) {
                systemSync.setPhoneDnd(deviceId: deviceId, enabled: !phoneDnd)
                appState.lastActionBanner = !phoneDnd ? "Enabled DND on phone" : "Disabled DND on phone"
            }

        case .reverseAudio:
            quickActionTile(
                title: appState.reverseAudioStreamer.isStreaming ? "Stop Audio" : "Reverse Audio",
                subtitle: appState.reverseAudioStreamer.isStreaming ? "Streaming Opus" : "Mac → Phone",
                icon: kind.symbolName,
                tint: appState.reverseAudioStreamer.isStreaming ? ContinuityTheme.emerald : ContinuityTheme.skyBlue
            ) {
                if appState.reverseAudioStreamer.isStreaming {
                    appState.reverseAudioStreamer.stopStreaming()
                } else {
                    let host = device?.lastKnownIp ?? ""
                    Task {
                        await appState.reverseAudioStreamer.startStreaming(
                            targetHost: host,
                            peerDeviceId: deviceId
                        )
                    }
                }
            }

        case .virtualCam:
            quickActionTile(
                title: appState.avBridge.isStreaming ? "Stop Cam" : "Virtual Cam",
                subtitle: appState.avBridge.isStreaming ? "Camera Live" : "Phone Webcam",
                icon: kind.symbolName,
                tint: appState.avBridge.isStreaming ? ContinuityTheme.emerald : ContinuityTheme.skyBlue
            ) {
                if appState.avBridge.isStreaming {
                    appState.avBridge.stopStream(deviceId: deviceId)
                } else if let deviceId {
                    appState.avBridge.startStream(deviceId: deviceId)
                } else {
                    onOpenDashboard(.mediaAndRemote)
                }
            }

        case .instantHotspot:
            quickActionTile(
                title: appState.instantHotspotRequested ? "Hotspot Active" : "Instant Hotspot",
                subtitle: appState.instantHotspotRequested ? "Connected" : "BLE 1-Click",
                icon: kind.symbolName,
                tint: appState.instantHotspotRequested ? ContinuityTheme.emerald : ContinuityTheme.skyBlue
            ) {
                appState.toggleInstantHotspot()
            }

        case .ecoProfile:
            let allProfiles = EcoPowerProfile.allCases
            let currentIdx = allProfiles.firstIndex(of: ecoPower.selectedProfile) ?? 0
            let nextProfile = allProfiles[(currentIdx + 1) % allProfiles.count]
            quickActionTile(
                title: "Eco Profile",
                subtitle: ecoPower.selectedProfile.rawValue.replacingOccurrences(of: "_", with: " ").capitalized,
                icon: kind.symbolName,
                tint: ContinuityTheme.emerald
            ) {
                ecoPower.selectProfile(nextProfile, syncToDeviceId: deviceId)
                appState.lastActionBanner = "Eco Profile: \(nextProfile.rawValue.replacingOccurrences(of: "_", with: " ").capitalized)"
            }

        case .lockOrRingPhone:
            quickActionTile(
                title: isRinging ? "Stop Alarm" : "Ring Phone",
                subtitle: isRinging ? "Ringing now" : "Override Silent",
                icon: kind.symbolName,
                tint: isRinging ? ContinuityTheme.crimson : ContinuityTheme.amber
            ) {
                if isRinging {
                    findMyPhone.stopRinging(deviceId: deviceId)
                } else {
                    findMyPhone.ringPhone(deviceId: deviceId)
                }
            }
        }
    }

    @ViewBuilder
    private func quickActionTile(
        title: String,
        subtitle: String,
        icon: String,
        tint: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: icon)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(tint.opacity(0.14)))

                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(ContinuityTheme.cardSurface))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(ContinuityTheme.hairlineBorder, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title), \(subtitle)")
    }

    private func handleFileDrop(providers: [NSItemProvider], deviceId: String?) -> Bool {
        let valid = providers.filter { $0.canLoadObject(ofClass: URL.self) }
        guard !valid.isEmpty else { return false }
        for provider in valid {
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                Task { @MainActor in
                    appState.sendOrQueueFiles([url], deviceId: deviceId)
                }
            }
        }
        return true
    }
}
