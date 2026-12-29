// Built with DroidLink by Vaibhav Tripathi.

import DroidLinkCore
import Foundation
import Network
import SwiftUI
import UIKit

public struct DiscoveredMacEndpoint: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let host: String
    public let port: UInt16
    public let deviceId: String?

    public init(id: String, name: String, host: String, port: UInt16, deviceId: String? = nil) {
        self.id = id
        self.name = name
        self.host = host
        self.port = port
        self.deviceId = deviceId
    }
}

public enum PairingFlowStatus: Equatable, Sendable {
    case idle
    case connecting(String)
    case awaitingApproval(macName: String, sasCode: String)
    case paired(MacHostProfile)
    case failed(String)
}

/// Central iOS companion session orchestrator managing multi-Mac profiles (Home/Office),
/// Bonjour `_droidlink._tcp` discovery, QR & 6-digit PIN pairing, mTLS WebSocket transport,
/// iOS capability negotiation, Share Extension spool draining, and all iOS feature services.
@MainActor
public final class IOSConnectionManager: ObservableObject {
    @Published public private(set) var connectionState: MTLSConnectionState = .disconnected
    @Published public private(set) var profiles: [MacHostProfile] = []
    @Published public private(set) var activeProfile: MacHostProfile?
    @Published public private(set) var discoveredMacs: [DiscoveredMacEndpoint] = []
    @Published public private(set) var negotiatedCapabilities: SharedNegotiatedCapabilities = SharedNegotiatedCapabilities(
        negotiatedVersion: DroidLinkPorts.protocolVersion,
        activeCapabilities: Set(DroidLinkCapabilities.defaultIOSV2)
    )
    @Published public private(set) var lastRttMs: Int?
    @Published public private(set) var rttHistoryMs: [Int] = []
    @Published public private(set) var pairingStatus: PairingFlowStatus = .idle
    @Published public private(set) var localFingerprintShort: String = ""
    @Published public private(set) var statusBannerMessage: String?
    @Published public private(set) var ecoPowerProfile: EcoPowerProfile = .balancedAuto
    @Published public private(set) var ecoPowerState: EcoPowerState = .connectedIdle
    @Published public private(set) var offlineQueueEntries: [OfflineQueueEntry] = []
    @Published public var lanOnlyStrictMode: Bool = false
    @Published public private(set) var macroDeckButtons: [MacroDeckButtonItem] = IOSConnectionManager.defaultMacroDeckButtons()
    @Published public private(set) var hiddenMacroButtonIds: Set<String> = []
    @Published public private(set) var allowedMacroShortcuts: Set<String> = ["Morning Workspace"]
    @Published public private(set) var lastMacroFeedback: String?

    public let platformProfile: PlatformCapabilityProfile = .iosDefault
    public let identityManager: DroidLinkLocalIdentityManager
    public let profileStore: MacHostProfileStore
    public let shareIPC: AppGroupShareIPC
    public let ecoPowerMachine: EcoPowerStateMachine
    public let offlineQueueStore: OfflineQueueStore

    public let transferClient: ParallelChunkedTransferClient
    public let quickNotes: SharedQuickNotesController
    public let bleProximity: IOSBleProximityService
    public let clipboard: IOSClipboardService
    public let trackpad: IOSTrackpadService
    public let cameraStream: IOSCameraStreamService
    public let webcamControlHandler: IOSWebcamControlHandler
    public let voiceDictation: IOSVoiceDictationService
    public let telemetry: IOSDeviceTelemetryService
    public let photoBackup: IOSPhotoBackupService
    public let reverseAudio: ReverseAudioReceiver
    public let continuityV3: SharedContinuityV3Controller
    public let sidecarDisplay: IOSSidecarDisplayService

    private var wsClient: MTLSWebSocketClient?
    private var localIdentity: DroidLinkIdentityMaterial?
    private var bonjourBrowser: NWBrowser?
    private let bonjourQueue = DispatchQueue(label: "com.droidlink.ios.bonjour", qos: .utility)
    private var reconnectTask: Task<Void, Never>?
    private var reconnectAttempt: Int = 0
    private var isBootstrapped = false
    private var pendingPairingContext: PendingPairingContext?

    private struct PendingPairingContext {
        let host: String
        let wsPort: UInt16
        let filePort: UInt16
        let macName: String
        let macDeviceId: String?
        let expectedFingerprint: String?
        let tokenOrPin: String
        let label: String
        let preset: MacLocationPreset
    }

    public init(
        appGroupIdentifier: String = DroidLinkAppMetadata.iosAppGroupIdentifier,
        inMemoryForTesting: Bool = false
    ) {
        self.identityManager = DroidLinkLocalIdentityManager(
            serviceIdentifier: "com.droidlink.ios.mtls.identity.v2",
            commonNamePrefix: "DroidLink-iOS"
        )
        self.profileStore = MacHostProfileStore(
            storageDirectory: inMemoryForTesting ? FileManager.default.temporaryDirectory.appendingPathComponent("dl_profiles_\(UUID().uuidString)") : nil,
            appGroupIdentifier: inMemoryForTesting ? nil : appGroupIdentifier,
            useKeychain: !inMemoryForTesting
        )
        self.shareIPC = AppGroupShareIPC(
            appGroupIdentifier: appGroupIdentifier,
            customDirectory: inMemoryForTesting ? FileManager.default.temporaryDirectory.appendingPathComponent("dl_spool_\(UUID().uuidString)") : nil
        )
        let savedProfileRaw = inMemoryForTesting ? nil : UserDefaults.standard.string(forKey: "droidlink.ios.ecoPowerProfile.v31")
        let initialEcoProfile = savedProfileRaw.flatMap(EcoPowerProfile.init(rawValue:)) ?? .balancedAuto
        self.ecoPowerMachine = EcoPowerStateMachine(initialState: .connectedIdle, profile: initialEcoProfile)
        let queueURL: URL? = inMemoryForTesting ? nil : FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("DroidLink", isDirectory: true)
            .appendingPathComponent("offline_queue_v31.json")
        self.offlineQueueStore = OfflineQueueStore(storageURL: queueURL)
        self.ecoPowerProfile = initialEcoProfile
        self.ecoPowerState = ecoPowerMachine.currentState
        self.offlineQueueEntries = offlineQueueStore.orderedEntries()

        let transferStore = TransferHistoryStore(databasePath: inMemoryForTesting ? ":memory:" : nil)
        let deviceName = UIDevice.current.name
        self.transferClient = ParallelChunkedTransferClient(
            store: transferStore,
            localDeviceNameProvider: { deviceName }
        )
        self.quickNotes = SharedQuickNotesController(inMemoryOnly: inMemoryForTesting, defaultAuthorId: "ios-local")
        self.bleProximity = IOSBleProximityService()
        self.clipboard = IOSClipboardService()
        self.trackpad = IOSTrackpadService()
        let camera = IOSCameraStreamService()
        self.cameraStream = camera
        self.webcamControlHandler = IOSWebcamControlHandler(cameraService: camera)
        self.voiceDictation = IOSVoiceDictationService()
        self.telemetry = IOSDeviceTelemetryService()
        self.photoBackup = IOSPhotoBackupService()
        self.reverseAudio = ReverseAudioReceiver()
        self.continuityV3 = SharedContinuityV3Controller(
            localPlatform: "ios",
            localDeviceNameProvider: { deviceName }
        )
        self.sidecarDisplay = IOSSidecarDisplayService()
    }

    public var isConnected: Bool {
        if case .connected = connectionState { return true }
        return false
    }

    public var pendingOfflineQueueCount: Int {
        offlineQueueEntries.count
    }

    public func selectEcoPowerProfile(_ profile: EcoPowerProfile) {
        ecoPowerMachine.setProfile(profile)
        ecoPowerProfile = profile
        UserDefaults.standard.set(profile.rawValue, forKey: "droidlink.ios.ecoPowerProfile.v31")
        let now = Int64(Date().timeIntervalSince1970)
        let transition = ecoPowerMachine.evaluate(
            input: EcoPowerInput(
                nowEpochSeconds: now,
                hasActiveStreamOrTransfer: cameraStream.isStreaming || photoBackup.isRunning,
                isScreenOn: true,
                isPeerReachable: isConnected,
                lastUserActivityEpochSeconds: now,
                batteryPercent: telemetry.batteryLevelPercent,
                isCharging: false
            )
        )
        ecoPowerState = transition.to
    }

    public func refreshOfflineQueue() {
        offlineQueueEntries = offlineQueueStore.orderedEntries()
    }

    public func flushOfflineQueue() {
        guard isConnected, let profile = activeProfile else { return }
        while let entry = offlineQueueStore.dequeueNextReady(forPeer: profile.deviceId) {
            if let filePath = entry.localFilePath,
               FileManager.default.fileExists(atPath: filePath),
               let host = connectedHost {
                transferClient.sendFile(
                    fileURL: URL(fileURLWithPath: filePath),
                    mimeType: "application/octet-stream",
                    peerDeviceId: profile.deviceId,
                    peerName: profile.friendlyLabel,
                    peerHost: host,
                    peerFingerprint: profile.pinnedCertFingerprint,
                    dataPort: profile.chunkedPort
                )
            }
            _ = try? offlineQueueStore.markVerified(entryId: entry.id, observedSha256Hex: entry.sha256Hex)
        }
        refreshOfflineQueue()
    }

    public var connectedHost: String? {
        if case .connected(let host, _, _) = connectionState { return host }
        return activeProfile?.primaryHost
    }

    public func bootstrap() {
        guard !isBootstrapped else { return }
        isBootstrapped = true

        do {
            let identity = try identityManager.ensureIdentity(deviceDisplayName: UIDevice.current.name)
            self.localIdentity = identity
            self.localFingerprintShort = String(identity.sha256Fingerprint.prefix(16)).uppercased()

            let client = MTLSWebSocketClient(localDeviceId: identity.deviceId)
            client.onStateChanged = { [weak self] newState in
                Task { @MainActor [weak self] in
                    self?.handleTransportStateChanged(newState)
                }
            }
            client.onEnvelopeReceived = { [weak self] envelope in
                Task { @MainActor [weak self] in
                    await self?.routeIncomingEnvelope(envelope)
                }
            }
            client.onLatencySampleMs = { [weak self] rtt in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.lastRttMs = rtt
                    self.rttHistoryMs.append(rtt)
                    if self.rttHistoryMs.count > 24 {
                        self.rttHistoryMs.removeFirst(self.rttHistoryMs.count - 24)
                    }
                }
            }
            self.wsClient = client
            attachServices(router: client, identity: identity)
        } catch {
            connectionState = .failed("TLS identity init failed: \(error.localizedDescription)")
        }

        reloadProfiles()
        startBonjourDiscovery()
        telemetry.startMonitoring()
        IOSPhotoBackupService.sharedHandler = { [weak self] in
            guard let self else { return false }
            return await self.photoBackup.runScheduledBackupIfEligible(
                activeProfile: self.activeProfile,
                transferClient: self.transferClient
            )
        }

        if let defaultProfile = activeProfile {
            connect(to: defaultProfile)
        }
        drainShareExtensionSpool()
    }

    public func handleAppDidBecomeActive() {
        reloadProfiles()
        telemetry.refreshNow()
        clipboard.pullLocalPasteboardIfChanged()
        drainShareExtensionSpool()
        if !isConnected, let profile = activeProfile {
            connect(to: profile)
        }
    }

    public func handleDeepLink(_ url: URL) {
        if url.scheme == "droidlink-ios" {
            drainShareExtensionSpool()
        } else if let invitation = try? DroidLinkPairingInvitation.parse(uri: url.absoluteString) {
            pairUsingInvitation(invitation, friendlyLabel: invitation.macName, preset: .home)
        }
    }

    // MARK: - Multi-Mac Profile Management

    public func reloadProfiles() {
        profiles = profileStore.allProfiles()
        if let current = activeProfile,
           let refreshed = profiles.first(where: { $0.deviceId == current.deviceId }) {
            activeProfile = refreshed
        } else {
            activeProfile = profileStore.activeDefaultProfile()
        }
    }

    public func switchActiveMac(_ profile: MacHostProfile) {
        profileStore.setDefaultProfile(deviceId: profile.deviceId)
        reloadProfiles()
        connect(to: profile)
    }

    public func updateProfile(
        deviceId: String,
        friendlyLabel: String,
        preset: MacLocationPreset,
        priority: Int
    ) {
        profileStore.updateMetadata(
            deviceId: deviceId,
            friendlyLabel: friendlyLabel,
            locationPreset: preset,
            priority: priority
        )
        reloadProfiles()
        if isConnected, let updated = profileStore.profile(for: deviceId) {
            Task {
                try? await wsClient?.send(
                    type: .hostProfileSync,
                    payload: HostProfileSyncPayload(
                        deviceId: updated.deviceId,
                        friendlyLabel: updated.friendlyLabel,
                        mdnsHostname: updated.mdnsHostname,
                        priority: updated.priority
                    ),
                    toDeviceId: updated.deviceId
                )
            }
        }
    }

    public func removeProfile(deviceId: String) {
        if activeProfile?.deviceId == deviceId {
            disconnect()
        }
        profileStore.remove(deviceId: deviceId)
        reloadProfiles()
    }

    // MARK: - Connection & Reconnect

    public func connect(to profile: MacHostProfile) {
        reconnectTask?.cancel()
        pendingPairingContext = nil
        activeProfile = profile
        guard let identity = localIdentity, let client = wsClient else { return }
        guard let host = profile.primaryHost, !host.isEmpty else {
            connectionState = .failed("No IP or hostname saved for \(profile.friendlyLabel)")
            return
        }

        let config = MTLSWebSocketConfiguration(
            host: host,
            port: profile.wsPort,
            expectedPeerFingerprint: profile.pinnedCertFingerprint,
            allowUnpinnedForPairing: false,
            localIdentity: identity
        )
        client.connect(configuration: config)
    }

    public func disconnect() {
        reconnectTask?.cancel()
        pendingPairingContext = nil
        wsClient?.disconnect()
        trackpad.stopSession()
        cameraStream.stopStreaming(reason: "disconnected")
        voiceDictation.onDisconnected()
        bleProximity.stop()
        reverseAudio.stop()
        continuityV3.stop()
        sidecarDisplay.stopDisplaySession(notifyMac: false)
        connectionState = .disconnected
    }

    // MARK: - QR & 6-Digit PIN Pairing

    public func pairUsingQRString(
        _ qrString: String,
        friendlyLabel: String? = nil,
        preset: MacLocationPreset = .home
    ) {
        do {
            let invitation = try DroidLinkPairingInvitation.parse(uri: qrString)
            pairUsingInvitation(invitation, friendlyLabel: friendlyLabel ?? invitation.macName, preset: preset)
        } catch {
            pairingStatus = .failed(error.localizedDescription)
        }
    }

    public func pairUsingInvitation(
        _ invitation: DroidLinkPairingInvitation,
        friendlyLabel: String,
        preset: MacLocationPreset
    ) {
        guard let host = invitation.candidateHosts.first, let identity = localIdentity, let client = wsClient else {
            pairingStatus = .failed("Missing Mac host or local TLS identity")
            return
        }
        reconnectTask?.cancel()
        pendingPairingContext = PendingPairingContext(
            host: host,
            wsPort: invitation.wsPort,
            filePort: invitation.filePort,
            macName: invitation.macName,
            macDeviceId: invitation.macDeviceId,
            expectedFingerprint: invitation.certFingerprint,
            tokenOrPin: invitation.pairingToken,
            label: friendlyLabel,
            preset: preset
        )
        pairingStatus = .connecting("Connecting to \(invitation.macName)...")

        let config = MTLSWebSocketConfiguration(
            host: host,
            port: invitation.wsPort,
            expectedPeerFingerprint: invitation.certFingerprint,
            allowUnpinnedForPairing: false,
            localIdentity: identity
        )
        client.connect(configuration: config)
    }

    public func pairUsingPIN(
        host: String,
        port: UInt16 = DroidLinkPorts.wsPort,
        pinCode: String,
        macName: String = "Mac",
        friendlyLabel: String = "",
        preset: MacLocationPreset = .home
    ) {
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedPin = pinCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedHost.isEmpty else {
            pairingStatus = .failed("Enter your Mac's IP address or .local hostname")
            return
        }
        guard trimmedPin.count == 6, trimmedPin.allSatisfy(\.isNumber) else {
            pairingStatus = .failed("Enter the 6-digit pairing PIN shown on your Mac")
            return
        }
        guard let identity = localIdentity, let client = wsClient else {
            pairingStatus = .failed("Local TLS identity unavailable")
            return
        }

        reconnectTask?.cancel()
        pendingPairingContext = PendingPairingContext(
            host: trimmedHost,
            wsPort: port,
            filePort: DroidLinkPorts.filePort,
            macName: macName,
            macDeviceId: nil,
            expectedFingerprint: nil,
            tokenOrPin: trimmedPin,
            label: friendlyLabel,
            preset: preset
        )
        pairingStatus = .connecting("Verifying 6-digit PIN with \(trimmedHost)...")

        let config = MTLSWebSocketConfiguration(
            host: trimmedHost,
            port: port,
            expectedPeerFingerprint: nil,
            allowUnpinnedForPairing: true,
            localIdentity: identity
        )
        client.connect(configuration: config)
    }

    // MARK: - Bonjour Discovery (`_droidlink._tcp`)

    public func startBonjourDiscovery() {
        bonjourBrowser?.cancel()
        let descriptor = NWBrowser.Descriptor.bonjour(type: DroidLinkPorts.mdnsServiceType, domain: "local.")
        let params = NWParameters()
        params.includePeerToPeer = true
        let browser = NWBrowser(for: descriptor, using: params)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            var items: [DiscoveredMacEndpoint] = []
            for result in results {
                if case .service(let name, let type, let domain, _) = result.endpoint {
                    let hostName = "\(name).\(domain)".replacingOccurrences(of: "..", with: ".")
                    items.append(DiscoveredMacEndpoint(
                        id: "\(name)|\(type)|\(domain)",
                        name: name,
                        host: hostName.hasSuffix(".") ? String(hostName.dropLast()) : hostName,
                        port: DroidLinkPorts.wsPort
                    ))
                }
            }
            Task { @MainActor [weak self] in
                self?.discoveredMacs = items.sorted { $0.name < $1.name }
            }
        }
        browser.start(queue: bonjourQueue)
        self.bonjourBrowser = browser
    }

    // MARK: - Share Extension Spool Drainer

    public func drainShareExtensionSpool() {
        let jobs = shareIPC.pendingJobs()
        guard !jobs.isEmpty else { return }
        guard let profile = activeProfile ?? profileStore.activeDefaultProfile() else { return }

        for job in jobs {
            let targetProfile = job.targetMacDeviceId.flatMap { profileStore.profile(for: $0) } ?? profile
            switch job.kind {
            case .file:
                if let fileURL = shareIPC.stagedFileURL(for: job),
                   let host = targetProfile.primaryHost {
                    transferClient.sendFile(
                        fileURL: fileURL,
                        mimeType: job.mimeType ?? "application/octet-stream",
                        peerDeviceId: targetProfile.deviceId,
                        peerName: targetProfile.friendlyLabel,
                        peerHost: host,
                        peerFingerprint: targetProfile.pinnedCertFingerprint,
                        dataPort: targetProfile.chunkedPort
                    )
                    shareIPC.completeJob(job, removeStagedFile: false)
                    statusBannerMessage = "Sending \(fileURL.lastPathComponent) to \(targetProfile.friendlyLabel)"
                }
            case .url:
                if let urlStr = job.textOrURL, isConnected {
                    Task {
                        try? await wsClient?.send(
                            type: .openLink,
                            payload: OpenLinkPayload(url: urlStr),
                            toDeviceId: targetProfile.deviceId
                        )
                    }
                    shareIPC.completeJob(job)
                    statusBannerMessage = "Opened link on \(targetProfile.friendlyLabel)"
                }
            case .text:
                if let text = job.textOrURL, isConnected {
                    clipboard.pushTextToMac(text)
                    shareIPC.completeJob(job)
                    statusBannerMessage = "Copied shared text to \(targetProfile.friendlyLabel)"
                }
            }
        }
    }

    // MARK: - Internal Transport & Routing

    private func attachServices(router: DroidLinkTransportRouter, identity: DroidLinkIdentityMaterial) {
        transferClient.attach(router: router)
        quickNotes.attach(router: router)
        bleProximity.attach(router: router, localFingerprint: identity.sha256Fingerprint)
        clipboard.attach(router: router)
        trackpad.attach(router: router)
        cameraStream.attach(router: router)
        webcamControlHandler.attach(router: router)
        voiceDictation.attach(router: router)
        telemetry.attach(router: router)
        photoBackup.attach(router: router)
        reverseAudio.attach(router: router)
        continuityV3.attach(router: router)
        sidecarDisplay.attach(router: router, localIdentity: identity.secIdentity)
    }

    private func handleTransportStateChanged(_ newState: MTLSConnectionState) {
        connectionState = newState
        switch newState {
        case .connected(let host, _, let peerFp):
            reconnectAttempt = 0
            if let pairing = pendingPairingContext {
                sendPairRequest(context: pairing, observedPeerFingerprint: peerFp)
            } else if let profile = activeProfile {
                profileStore.recordConnection(deviceId: profile.deviceId, host: host)
                reloadProfiles()
                sendAuthHello(targetDeviceId: profile.deviceId)
                bleProximity.configure(
                    peerDeviceId: profile.deviceId,
                    peerName: profile.friendlyLabel,
                    peerFingerprint: profile.pinnedCertFingerprint
                )
                trackpad.configureTarget(host: host, port: DroidLinkPorts.trackpadUdpPort)
                cameraStream.configureTarget(host: host, port: DroidLinkPorts.virtualWebcamPort)
                sidecarDisplay.configureTarget(
                    host: host,
                    port: DroidLinkPorts.extendedDisplayStreamPort,
                    peerFingerprint: profile.pinnedCertFingerprint,
                    macDeviceId: profile.deviceId
                )
                transferClient.startInboundDataListener(expectedPeerFingerprint: profile.pinnedCertFingerprint)
                drainShareExtensionSpool()
            }

        case .failed(let message):
            voiceDictation.onDisconnected()
            if pendingPairingContext != nil {
                pairingStatus = .failed(message)
                pendingPairingContext = nil
            } else if activeProfile != nil {
                scheduleReconnect()
            }

        case .disconnected:
            voiceDictation.onDisconnected()

        case .connecting:
            break
        }
    }

    private func sendPairRequest(context: PendingPairingContext, observedPeerFingerprint: String) {
        guard let identity = localIdentity, let client = wsClient else { return }
        let effectiveMacFp = context.expectedFingerprint ?? observedPeerFingerprint
        let sas = DroidLinkCrypto.sasCode(fingerprintA: identity.sha256Fingerprint, fingerprintB: effectiveMacFp)
        pairingStatus = .awaitingApproval(macName: context.macName, sasCode: sas)

        let payload = PairRequestPayload(
            deviceId: identity.deviceId,
            deviceName: UIDevice.current.name,
            deviceModel: UIDevice.current.model,
            platform: DroidLinkPlatform.ios.rawValue,
            osVersion: UIDevice.current.systemVersion,
            appVersion: DroidLinkAppMetadata.appVersion,
            certFingerprint: identity.sha256Fingerprint,
            certPem: identity.certificatePEM,
            pairingToken: context.tokenOrPin,
            wsPort: Int(DroidLinkPorts.wsPort),
            filePort: Int(DroidLinkPorts.filePort),
            replaceExisting: true
        )
        Task {
            try? await client.send(type: .pairRequest, payload: payload, toDeviceId: context.macDeviceId)
        }
    }

    private func sendAuthHello(targetDeviceId: String?) {
        guard let identity = localIdentity, let client = wsClient else { return }
        let hello = AuthHelloPayload(
            protocolVersion: DroidLinkPorts.protocolVersion,
            deviceId: identity.deviceId,
            deviceName: UIDevice.current.name,
            deviceModel: UIDevice.current.model,
            platform: DroidLinkPlatform.ios.rawValue,
            osVersion: UIDevice.current.systemVersion,
            appVersion: DroidLinkAppMetadata.appVersion,
            certFingerprint: identity.sha256Fingerprint,
            capabilities: DroidLinkCapabilities.defaultIOSV2
        )
        Task {
            try? await client.send(type: .authHello, payload: hello, toDeviceId: targetDeviceId)
            quickNotes.requestFullSync(deviceId: targetDeviceId)
            clipboard.requestSync(deviceId: targetDeviceId)
            telemetry.pushCurrentStatus(toDeviceId: targetDeviceId)
        }
    }

    private func routeIncomingEnvelope(_ envelope: RawWireEnvelope) async {
        switch envelope.type {
        case .pairResponse:
            if let resp = try? envelope.decodePayload(PairResponsePayload.self) {
                handlePairResponse(resp)
            }
        case .authAck:
            if let ack = try? envelope.decodePayload(AuthAckPayload.self) {
                negotiatedCapabilities = SharedProtocolNegotiator.negotiate(
                    localVersion: DroidLinkPorts.protocolVersion,
                    peerVersion: ack.protocolVersion,
                    localCapabilities: DroidLinkCapabilities.defaultIOSV2,
                    peerCapabilities: ack.negotiatedCapabilities.isEmpty ? DroidLinkCapabilities.defaultFullV2 : ack.negotiatedCapabilities
                )
            }
        case .openLink:
            if let link = try? envelope.decodePayload(OpenLinkPayload.self),
               let url = URL(string: link.url),
               url.scheme == "https" || url.scheme == "http" {
                await UIApplication.shared.open(url)
            }
        case .macroDeckState:
            if let remote = try? envelope.decodePayload(MacroDeckStatePayload.self) {
                applyRemoteMacroDeckState(remote)
            }
        case .macroDeckResult:
            if let result = try? envelope.decodePayload(MacroDeckResultPayload.self) {
                applyMacroDeckResult(result)
            }
        default:
            break
        }

        let modules: [DroidLinkFeatureModule] = [
            transferClient,
            quickNotes,
            bleProximity,
            clipboard,
            trackpad,
            cameraStream,
            webcamControlHandler,
            telemetry,
            photoBackup,
            reverseAudio,
            continuityV3,
            sidecarDisplay
        ]
        for module in modules where module.handledTypes.contains(envelope.type) {
            await module.handle(envelope: envelope)
        }
    }

    private func handlePairResponse(_ response: PairResponsePayload) {
        guard let context = pendingPairingContext else { return }
        pendingPairingContext = nil
        guard response.accepted else {
            pairingStatus = .failed(response.reason ?? "Pairing declined on Mac")
            wsClient?.disconnect()
            return
        }

        let profile = MacHostProfile(
            deviceId: response.deviceId,
            macName: response.deviceName,
            friendlyLabel: context.label.isEmpty ? response.deviceName : context.label,
            locationPreset: context.preset,
            mdnsHostname: context.host.hasSuffix(".local") ? context.host : nil,
            lastKnownIps: [context.host],
            wsPort: UInt16(clamping: response.wsPort),
            filePort: UInt16(clamping: response.filePort),
            pinnedCertFingerprint: response.certFingerprint,
            isDefault: true,
            lastConnectedAt: Date()
        )
        let saved = profileStore.upsert(profile)
        reloadProfiles()
        activeProfile = saved
        pairingStatus = .paired(saved)

        if let identity = localIdentity {
            Task {
                try? await wsClient?.send(
                    type: .pairConfirm,
                    payload: PairConfirmPayload(
                        deviceId: identity.deviceId,
                        paired: true,
                        certFingerprint: identity.sha256Fingerprint
                    ),
                    toDeviceId: saved.deviceId
                )
            }
        }
        sendAuthHello(targetDeviceId: saved.deviceId)
    }

    private func scheduleReconnect() {
        reconnectTask?.cancel()
        guard let profile = activeProfile else { return }
        reconnectAttempt = min(reconnectAttempt + 1, 5)
        let delaySeconds = Double(min(16, 1 << reconnectAttempt))
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delaySeconds * 1_000_000_000))
            guard let self, !Task.isCancelled, !self.isConnected else { return }
            self.connect(to: profile)
        }
    }

    // MARK: - [FEAT-16] Touch Macro Deck

    public var visibleMacroButtons: [MacroDeckButtonItem] {
        macroDeckButtons.filter { !hiddenMacroButtonIds.contains($0.buttonId) }
    }

    public func requestMacroDeckSync() {
        guard let client = wsClient else { return }
        let snapshot = MacroDeckStatePayload(
            deckId: "default",
            profileName: "DroidLink Studio Deck",
            buttons: macroDeckButtons
        )
        Task {
            try? await client.send(type: .macroDeckState, payload: snapshot, toDeviceId: activeProfile?.deviceId)
        }
    }

    public func triggerMacroButton(_ button: MacroDeckButtonItem) {
        let arg: String? = (button.actionKind == "run_shortcut") ? (button.badgeText ?? button.label) : nil
        let trigger = MacroDeckTriggerPayload(
            invocationId: UUID().uuidString,
            deckId: "default",
            buttonId: button.buttonId,
            pressKind: "tap",
            argument: arg
        )
        lastMacroFeedback = "Triggered \(button.label)"
        guard let client = wsClient else { return }
        Task {
            try? await client.send(type: .macroDeckTrigger, payload: trigger, toDeviceId: activeProfile?.deviceId)
        }
    }

    public func moveMacroButton(buttonId: String, offset: Int) {
        guard let idx = macroDeckButtons.firstIndex(where: { $0.buttonId == buttonId }) else { return }
        let target = idx + offset
        guard macroDeckButtons.indices.contains(target) else { return }
        let item = macroDeckButtons.remove(at: idx)
        macroDeckButtons.insert(item, at: target)
    }

    public func setMacroButtonVisible(_ visible: Bool, buttonId: String) {
        if visible {
            hiddenMacroButtonIds.remove(buttonId)
        } else {
            hiddenMacroButtonIds.insert(buttonId)
        }
    }

    @discardableResult
    public func addAllowlistedMacroShortcut(_ rawName: String) -> Bool {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 64, !trimmed.hasPrefix("-"), !trimmed.contains("..") else {
            lastMacroFeedback = "Shortcut name contains disallowed characters"
            return false
        }
        let allowedChars = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " _.-"))
        guard trimmed.unicodeScalars.allSatisfy({ allowedChars.contains($0) }) else {
            lastMacroFeedback = "Shortcut name contains disallowed characters"
            return false
        }
        allowedMacroShortcuts.insert(trimmed)
        let id = "shortcut_\(trimmed.lowercased().replacingOccurrences(of: " ", with: "_"))"
        if !macroDeckButtons.contains(where: { $0.buttonId == id }) {
            macroDeckButtons.append(
                MacroDeckButtonItem(
                    buttonId: id,
                    label: trimmed,
                    iconName: "sparkles",
                    accentHex: "#EC4899",
                    actionKind: "run_shortcut",
                    isToggle: false,
                    isActive: false,
                    badgeText: trimmed
                )
            )
        }
        lastMacroFeedback = "Added Shortcut '\(trimmed)'"
        return true
    }

    public func resetMacroDeckDefaults() {
        hiddenMacroButtonIds = []
        allowedMacroShortcuts = ["Morning Workspace"]
        macroDeckButtons = Self.defaultMacroDeckButtons()
        lastMacroFeedback = "Reset Macro Deck to defaults"
    }

    private func applyRemoteMacroDeckState(_ remote: MacroDeckStatePayload) {
        let byId = Dictionary(uniqueKeysWithValues: remote.buttons.map { ($0.buttonId, $0) })
        var updated = macroDeckButtons.map { byId[$0.buttonId] ?? $0 }
        let existingIds = Set(updated.map(\.buttonId))
        for btn in remote.buttons where !existingIds.contains(btn.buttonId) {
            updated.append(btn)
        }
        macroDeckButtons = updated
    }

    private func applyMacroDeckResult(_ result: MacroDeckResultPayload) {
        if let active = result.isActive,
           let idx = macroDeckButtons.firstIndex(where: { $0.buttonId == result.buttonId }) {
            let old = macroDeckButtons[idx]
            macroDeckButtons[idx] = MacroDeckButtonItem(
                buttonId: old.buttonId,
                label: old.label,
                iconName: old.iconName,
                accentHex: old.accentHex,
                actionKind: old.actionKind,
                isToggle: old.isToggle,
                isActive: active,
                badgeText: active ? "ON" : "OFF"
            )
        }
        if let msg = result.feedbackMessage {
            lastMacroFeedback = msg
        }
    }

    private static func defaultMacroDeckButtons() -> [MacroDeckButtonItem] {
        [
            MacroDeckButtonItem(buttonId: "mute_mic", label: "Mute Mic", iconName: "mic.slash.fill", accentHex: "#EF4444", actionKind: "mute_conference_mic", isToggle: true, isActive: false, badgeText: "LIVE"),
            MacroDeckButtonItem(buttonId: "virtual_cam", label: "Virtual Cam", iconName: "video.fill", accentHex: "#10B981", actionKind: "toggle_virtual_cam", isToggle: true, isActive: false, badgeText: "OFF"),
            MacroDeckButtonItem(buttonId: "screenshot", label: "Screenshot", iconName: "camera.viewfinder", accentHex: "#38BDF8", actionKind: "capture_screenshot", isToggle: false, isActive: false, badgeText: "MAC"),
            MacroDeckButtonItem(buttonId: "split_left", label: "Split Left", iconName: "rectangle.lefthalf.filled", accentHex: "#6366F1", actionKind: "split_window_left", isToggle: false, isActive: false, badgeText: "50%"),
            MacroDeckButtonItem(buttonId: "split_right", label: "Split Right", iconName: "rectangle.righthalf.filled", accentHex: "#6366F1", actionKind: "split_window_right", isToggle: false, isActive: false, badgeText: "50%"),
            MacroDeckButtonItem(buttonId: "dark_mode", label: "Dark Mode", iconName: "moon.stars.fill", accentHex: "#8B5CF6", actionKind: "toggle_dark_mode", isToggle: true, isActive: false, badgeText: "LIGHT"),
            MacroDeckButtonItem(buttonId: "caffeine", label: "Caffeine", iconName: "cup.and.saucer.fill", accentHex: "#F59E0B", actionKind: "toggle_caffeine", isToggle: true, isActive: false, badgeText: "IDLE"),
            MacroDeckButtonItem(buttonId: "media_play_pause", label: "Play / Pause", iconName: "playpause.fill", accentHex: "#10B981", actionKind: "media_play_pause", isToggle: false, isActive: false, badgeText: "MEDIA"),
            MacroDeckButtonItem(buttonId: "volume_down", label: "Vol -", iconName: "speaker.wave.1.fill", accentHex: "#38BDF8", actionKind: "volume_down", isToggle: false, isActive: false, badgeText: "-10%"),
            MacroDeckButtonItem(buttonId: "volume_up", label: "Vol +", iconName: "speaker.wave.3.fill", accentHex: "#38BDF8", actionKind: "volume_up", isToggle: false, isActive: false, badgeText: "+10%"),
            MacroDeckButtonItem(buttonId: "vscode_build", label: "VS Code Build", iconName: "hammer.fill", accentHex: "#0EA5E9", actionKind: "vscode_build", isToggle: false, isActive: false, badgeText: "⌘⇧B"),
            MacroDeckButtonItem(buttonId: "shortcut_primary", label: "Morning Workspace", iconName: "sparkles", accentHex: "#EC4899", actionKind: "run_shortcut", isToggle: false, isActive: false, badgeText: "Morning Workspace")
        ]
    }
}
