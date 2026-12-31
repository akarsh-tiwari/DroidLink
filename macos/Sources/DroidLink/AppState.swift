import AppKit
import Combine
import DroidLinkCore
import ServiceManagement

struct FPSReading: Equatable {
    var fps: Int
    var skipped: Int
}

/// Central `@MainActor` state store coordinating DroidLink Continuity (Bonjour, TLS WebSocket,
/// TLS TCP File Transfer, Universal Clipboard, Notifications, Calls/SMS, Share Extension IPC)
/// alongside ADB, scrcpy screen mirroring, and Quick Share.
@MainActor
final class AppState: ObservableObject {
    static let shared = AppState()

    // MARK: Live ADB & Mirroring Status

    @Published var devices: [Device] = []
    @Published var isMirroring = false
    @Published var busyMessage: String?
    @Published var lastError: FriendlyError?
    @Published var launchAtLogin = false
    @Published var quality: ConnectionQuality?
    @Published var isCheckingQuality = false
    @Published var fps: FPSReading?
    @Published var mirroringLabel: String?
    @Published var mirroringInPocketMode = false
    @Published var macRouterIP: String?
    @Published var quickShareStatus = QuickShareReceiver.Status.off
    @Published var battery: PhoneBattery?
    @Published var recordingWanted = false
    @Published var recordingFile: URL?
    @Published var lastCapture: URL?
    @Published var phoneApps: (phone: String, apps: [PhoneApp])?
    @Published var isLoadingApps = false

    // MARK: Live DroidLink Continuity Ecosystem Status

    @Published var continuityConnected = false
    @Published var continuityPhase: ContinuityConnectionPhase = .disconnected
    @Published var activeContinuityDevice: TrustedAndroidDevice?
    @Published var continuityTransport: ContinuityTransportKind?
    @Published var continuityPeerHost: String = ""
    @Published var continuityPort: Int = Int(DroidLinkProtocol.defaultControlPort)
    @Published var continuityLatencyMs: Int?
    @Published var discoveredPeers: [DiscoveredDroidLinkPeer] = []
    @Published var trustedDevices: [TrustedAndroidDevice] = []
    @Published var pendingPairingPrompt: PendingPairingRequest?
    @Published var droidLinkPairingURI: String?
    @Published var droidLinkPairingPIN: String = ""
    @Published var localMacLANIP: String = ""
    @Published var trustResetRequired: Bool = false
    @Published var continuityStatusError: String?
    @Published var handoffFeedbackMessage: String?

    @Published var mirroredNotifications: [V1NotificationPostPayload] = []
    @Published var activeCall: CallEventPayload?
    @Published var recentCalls: [CallEventPayload] = []
    @Published var recentSms: [SmsEventPayload] = []
    @Published var transferJobs: [ContinuityTransferJob] = []
    @Published var negotiatedProtocolVersion: Int = 1
    @Published var negotiatedCapabilities: Set<String> = []
    @Published var bleProximityEnabled: Bool = true

    // MARK: User Settings (persisted locally in UserDefaults, zero telemetry)

    let defaults = UserDefaults.standard

    @Published var preset: QualityPreset {
        didSet {
            defaults.set(preset.rawValue, forKey: "preset")
            if preset.turnsAudioOff { audio = false }
        }
    }
    @Published var pocketMode: Bool {
        didSet {
            defaults.set(pocketMode, forKey: "pocketMode")
            if isMirroring, pocketMode != mirroringInPocketMode { restartMirror() }
        }
    }
    @Published var stayAwake: Bool     { didSet { defaults.set(stayAwake, forKey: "stayAwake") } }
    @Published var realKeyboard: Bool  { didSet { defaults.set(realKeyboard, forKey: "realKeyboard") } }
    @Published var audio: Bool         { didSet { defaults.set(audio, forKey: "audio") } }
    @Published var showFPS: Bool       { didSet { defaults.set(showFPS, forKey: "showFPS") } }
    @Published var alwaysOnTop: Bool {
        didSet {
            defaults.set(alwaysOnTop, forKey: "alwaysOnTop")
            if isMirroring, alwaysOnTop != mirroringOnTop { restartMirror() }
        }
    }
    @Published var autoDisableWirelessOnQuit: Bool {
        didSet { defaults.set(autoDisableWirelessOnQuit, forKey: "autoDisableWirelessOnQuit") }
    }
    @Published var quickShareOn: Bool {
        didSet {
            defaults.set(quickShareOn, forKey: "quickShareReceive")
            applyQuickShare()
        }
    }

    // Continuity Toggles
    @Published var autoReconnectEnabled: Bool {
        didSet { defaults.set(autoReconnectEnabled, forKey: "autoReconnectEnabled") }
    }
    @Published var clipboardSyncEnabled: Bool {
        didSet {
            defaults.set(clipboardSyncEnabled, forKey: "clipboardSyncEnabled")
            clipboardManager.isEnabled = clipboardSyncEnabled
            clipboardV2.autoSyncEnabled = clipboardSyncEnabled
        }
    }
    @Published var clipboardImageSyncEnabled: Bool {
        didSet {
            defaults.set(clipboardImageSyncEnabled, forKey: "clipboardImageSyncEnabled")
            clipboardManager.syncImages = clipboardImageSyncEnabled
        }
    }
    @Published var notificationSyncEnabled: Bool {
        didSet { defaults.set(notificationSyncEnabled, forKey: "notificationSyncEnabled") }
    }
    @Published var callAndSmsAlertsEnabled: Bool {
        didSet { defaults.set(callAndSmsAlertsEnabled, forKey: "callAndSmsAlertsEnabled") }
    }
    @Published var lowBatteryAlertsEnabled: Bool {
        didSet { defaults.set(lowBatteryAlertsEnabled, forKey: "lowBatteryAlertsEnabled") }
    }
    @Published var autoAcceptTrustedTransfers: Bool {
        didSet { defaults.set(autoAcceptTrustedTransfers, forKey: "autoAcceptTrustedTransfers") }
    }
    @Published var autoOpenReceivedLinks: Bool {
        didSet { defaults.set(autoOpenReceivedLinks, forKey: "autoOpenReceivedLinks") }
    }
    @Published var sudoUnlockEnabled: Bool {
        didSet {
            defaults.set(sudoUnlockEnabled, forKey: "droidlink.security.sudo_unlock_enabled.v31")
            if sudoUnlockEnabled {
                biometricAuthServer.start()
            } else {
                biometricAuthServer.stop()
            }
        }
    }

    var savedIP: String? {
        get {
            guard let ip = defaults.string(forKey: "lastPhoneIP"), Validation.isPrivateLANIPv4(ip) else { return nil }
            return ip
        }
        set {
            if let ip = newValue, Validation.isPrivateLANIPv4(ip) {
                defaults.set(ip, forKey: "lastPhoneIP")
            } else {
                defaults.removeObject(forKey: "lastPhoneIP")
            }
        }
    }
    var lastWasHotspot: Bool {
        get { defaults.bool(forKey: "lastWasHotspot") }
        set { defaults.set(newValue, forKey: "lastWasHotspot") }
    }
    let wirelessPort = 5555

    // MARK: Core Engines

    let adb: ADB?
    let scrcpyURL: URL?
    let scrcpy = ScrcpyRunner()
    let quickShare = QuickShareReceiver()
    let keychain = DroidLinkKeychain.shared
    let trustStore = DeviceTrustStore()
    let usbMonitor = MacUsbDeviceMonitor()
    let networkPathMonitor = MacNetworkPathMonitor()
    let sessionManager = DroidLinkSessionManager()
    let transferEngine = DroidLinkTransferEngine()
    let clipboardManager = ClipboardSyncManager()
    let notificationManager = NotificationSyncManager()
    let cameraExtensionManager = CameraExtensionManager()
    let virtualMicDriverManager = VirtualMicDriverManager()
    let sharedMicRing = SharedMicRingBuffer()
    lazy var v2TransportRouter: SessionV2TransportRouter = SessionV2TransportRouter(
        localDeviceId: keychain.localDeviceId,
        sessionManager: sessionManager
    )
    lazy var ecoPower = EcoPowerCoordinator(router: v2TransportRouter)
    lazy var privacyShield = PrivacyShieldManager(router: v2TransportRouter)
    lazy var offlineQueue = OfflineQueueCoordinator()
    let extensionCircuitBreaker = ExtensionCircuitBreaker()
    lazy var diagnosticsHealth = DiagnosticsAndHealthManager(
        router: v2TransportRouter,
        circuitBreaker: extensionCircuitBreaker
    )
    lazy var virtualAvBridge = VirtualAvBridge(
        router: v2TransportRouter,
        keychain: keychain,
        cameraExtensionManager: cameraExtensionManager,
        virtualMicDriverManager: virtualMicDriverManager,
        sharedMicRing: sharedMicRing
    )
    lazy var zeroAdbMirror = ZeroAdbMirrorReceiver(
        router: v2TransportRouter,
        keychain: keychain
    )
    lazy var multiNetwork = MultiNetworkTransportManager(router: v2TransportRouter)
    lazy var continuityV3 = ContinuityV3Manager(router: v2TransportRouter)
    lazy var trackpadReceiver = WirelessTrackpadReceiver(router: v2TransportRouter)
    lazy var reverseAudioStreamer = ReverseAudioStreamer(router: v2TransportRouter)
    lazy var proximityAutoLockManager = ProximityAutoLockManager(
        keychain: keychain,
        router: v2TransportRouter
    )
    lazy var bleProximityEngine = BleProximityEngine(
        keychain: keychain,
        router: v2TransportRouter,
        activePayloadSummaryProvider: { [weak self] in
            MainActor.assumeIsolated {
                self?.activeChipkaoPayloadSummary() ?? "Active Mac Clipboard / Share"
            }
        }
    )
    lazy var parallelChunkedTransfer = ParallelChunkedTransferEngine(
        keychain: keychain,
        router: v2TransportRouter
    )
    lazy var notificationSyncV2 = NotificationSyncModule(router: v2TransportRouter)
    lazy var smsAndCallV2 = SmsAndCallModule(router: v2TransportRouter)
    lazy var systemSyncV2 = SystemSyncModule(router: v2TransportRouter)
    lazy var clipboardV2 = ClipboardHistoryModule(router: v2TransportRouter)
    lazy var findMyMac = FindMyMacModule(router: v2TransportRouter)
    lazy var screenshotAutoPush = ScreenshotAutoPushModule(router: v2TransportRouter)
    lazy var quickNotes = QuickNotesModule(router: v2TransportRouter)
    lazy var scheduledBackup = ScheduledBackupModule(router: v2TransportRouter)
    lazy var wirelessVfs = WirelessVfsClient(router: v2TransportRouter)
    lazy var fileSyncV2 = FileAndFolderSyncModule(router: v2TransportRouter)
    let quickShareSender = QuickShareSender()
    lazy var onDeviceOcr = OnDeviceOcrEngine(router: v2TransportRouter)
    lazy var universalControl = UniversalControlManager(router: v2TransportRouter)
    lazy var sidecarDisplay = SidecarVirtualDisplayManager(router: v2TransportRouter, keychain: keychain)
    lazy var macRemoteDesktop = MacRemoteDesktopManager(router: v2TransportRouter, keychain: keychain, trustStore: trustStore)
    lazy var instantHotspot = InstantHotspotClient(router: v2TransportRouter)
    lazy var continuityScanner = ContinuityScannerManager(router: v2TransportRouter)
    lazy var callAudioHelper = CallAudioAndHfpHelper(router: v2TransportRouter)
    lazy var contextAutomation = ContextAutomationManager(router: v2TransportRouter)
    lazy var webcamLiveControl = WebcamLiveControlClient(router: v2TransportRouter)
    let bandwidthQos = BandwidthQosController()
    let liveDictation = LiveDictationReceiver()
    lazy var biometricAuthServer = BiometricAuthSocketServer(router: v2TransportRouter)
    lazy var localIpcBridge = LocalIpcBridgeServer(router: v2TransportRouter)
    lazy var mediaAndRemote = MediaAndRemoteModule(router: v2TransportRouter)
    lazy var findMyPhone = FindMyPhoneModule(router: v2TransportRouter)
    lazy var macroDeck = MacroDeckActionExecutor(router: v2TransportRouter)
    lazy var webCompanion: LocalWebCompanionServer = LocalWebCompanionServer(
        macName: QuickShareReceiver.macName(),
        clipboardModule: clipboardV2,
        fileSyncModule: fileSyncV2,
        quickNotesModule: quickNotes,
        mediaModule: mediaAndRemote,
        androidDevicesProvider: { [weak self] in
            self?.trustedDevices.map(\.deviceId) ?? []
        }
    )
    lazy var discovery = DroidLinkDiscovery(localDeviceId: keychain.localDeviceId)
    lazy var githubUpdater: GitHubAppUpdater = {
        let shield = privacyShield
        return GitHubAppUpdater(
            currentVersion: Self.appVersion,
            lanOnlyStrictModeProvider: { shield.isLanOnlyStrictModeActive },
            onAuditEvent: { [weak self] category, summary in
                self?.privacyShield.recordAudit(category: category, summary: summary)
            }
        )
    }()
    var updaterCancellables: Set<AnyCancellable> = []

    var mirroredSerial: String?
    var forwardedUSBSerial: String?
    var currentLocalActivity: NSUserActivity?
    private var refreshTimer: Timer?
    /// One-shot reconnect backoff timer (`[OPT-2]`); strictly `nil` while connected so macOS App Nap activates cleanly.
    var reconnectTimer: Timer?
    var reconnectBackoffSteps = 0
    var nextReconnectProbeAt: Date = .distantPast
    /// Pending Zero-ADB wireless VFS `fs_list` requests keyed by `requestId` (`[FIX-3]`).
    var pendingVfsListRequests: [String: CheckedContinuation<FolderListing?, Never>] = [:]

    private var encoderCache: [String: String?] = [:]
    private var encoderTweaksRejected: Set<String> = []
    var qualityCheck: (link: ConnectionQuality.Link, task: Task<ConnectionQuality, Never>)?
    private var currentLaunch: (settings: StreamSettings, target: Device, usedTweaks: Bool, startedAt: Date,
                                startApp: String?)?
    private var relaunchAfterStop: (settings: StreamSettings, target: Device, startApp: String?)?
    private var mirroringOnTop = false
    var batteryReadAt: Date?
    private var pocketGuard: Task<Void, Never>?
    private var pocketWakeUps: [Date] = []
    private let isFirstLaunch: Bool

    private init() {
        adb = ToolLocator.findADB().map { ADB(executable: $0) }
        scrcpyURL = ToolLocator.findScrcpy()
        isFirstLaunch = defaults.object(forKey: "settingsVersion") == nil

        if defaults.integer(forKey: "settingsVersion") < 2 {
            defaults.set(QualityPreset.auto.rawValue, forKey: "preset")
            defaults.set(2, forKey: "settingsVersion")
        }
        preset = QualityPreset(rawValue: defaults.string(forKey: "preset") ?? "") ?? .auto
        pocketMode = defaults.object(forKey: "pocketMode") as? Bool ?? false
        stayAwake = defaults.object(forKey: "stayAwake") as? Bool ?? true
        realKeyboard = defaults.bool(forKey: "realKeyboard")
        audio = defaults.object(forKey: "audio") as? Bool ?? true
        showFPS = defaults.bool(forKey: "showFPS")
        alwaysOnTop = defaults.bool(forKey: "alwaysOnTop")
        autoDisableWirelessOnQuit = defaults.object(forKey: "autoDisableWirelessOnQuit") as? Bool ?? false
        quickShareOn = defaults.object(forKey: "quickShareReceive") as? Bool ?? true

        autoReconnectEnabled = defaults.object(forKey: "autoReconnectEnabled") as? Bool ?? true
        clipboardSyncEnabled = defaults.object(forKey: "clipboardSyncEnabled") as? Bool ?? true
        clipboardImageSyncEnabled = defaults.object(forKey: "clipboardImageSyncEnabled") as? Bool ?? true
        notificationSyncEnabled = defaults.object(forKey: "notificationSyncEnabled") as? Bool ?? true
        callAndSmsAlertsEnabled = defaults.object(forKey: "callAndSmsAlertsEnabled") as? Bool ?? true
        lowBatteryAlertsEnabled = defaults.object(forKey: "lowBatteryAlertsEnabled") as? Bool ?? true
        autoAcceptTrustedTransfers = defaults.object(forKey: "autoAcceptTrustedTransfers") as? Bool ?? true
        autoOpenReceivedLinks = defaults.object(forKey: "autoOpenReceivedLinks") as? Bool ?? true
        sudoUnlockEnabled = defaults.bool(forKey: "droidlink.security.sudo_unlock_enabled.v31")

        clipboardManager.isEnabled = clipboardSyncEnabled
        clipboardManager.syncImages = clipboardImageSyncEnabled
        trustedDevices = keychain.loadTrustedDevices()
    }

    // MARK: Derived Properties

    var toolsFound: Bool { adb != nil && scrcpyURL != nil }
    var isBusy: Bool { busyMessage != nil }
    var hasUSBDevice: Bool { devices.contains { $0.connection == .usb && $0.isReady } }
    var wirelessActive: Bool { devices.contains { $0.connection == .wifi } }
    var activeContinuityPeerName: String? { activeContinuityDevice?.name }
    var macDeviceName: String { QuickShareReceiver.macName() }

    var shortCertificateFingerprint: String {
        guard let fp = (try? keychain.ensureIdentity())?.fingerprint else {
            return keychain.lastIdentityError ?? "Unavailable"
        }
        return stride(from: 0, to: min(32, fp.count), by: 4).map { idx -> String in
            let start = fp.index(fp.startIndex, offsetBy: idx)
            let end = fp.index(start, offsetBy: min(4, fp.count - idx))
            return String(fp[start..<end])
        }.joined(separator: ":")
    }

    func isHotspot(_ device: Device) -> Bool {
        guard device.connection == .wifi, let ip = ADB.ipAddress(ofSerial: device.serial) else { return false }
        return ip == macRouterIP
    }
    var isOnHotspot: Bool { devices.contains { $0.isReady && isHotspot($0) } }

    var transportBadgeText: String {
        if continuityConnected {
            let isUSB = continuityTransport == .usb
            let isHotspotLink = !isUSB && (continuityPeerHost == macRouterIP || continuityTransport == .hotspot)
            return MacNetwork.currentTransportBadge(isUSB: isUSB, isHotspot: isHotspotLink)
        }
        if let phone = currentPhone {
            return MacNetwork.currentTransportBadge(isUSB: phone.connection == .usb, isHotspot: isHotspot(phone))
        }
        return continuityPhase.rawValue
    }

    var statusText: String {
        let ready = devices.filter(\.isReady)
        let usb = ready.first { $0.connection == .usb }
        let wifi = ready.first { $0.connection == .wifi }

        if continuityConnected, let peer = activeContinuityDevice {
            return "Connected to \(peer.name) · \(transportBadgeText)"
        }
        if trustResetRequired {
            return "Trust Reset — Re-pair required"
        }
        if continuityPhase == .handshaking {
            return "Reconnecting to Android…"
        }
        let name = (usb ?? wifi).map { " (\($0.displayName))" } ?? ""
        let wifiKind = wifi.map { isHotspot($0) ? "Hotspot" : "Wi-Fi ADB" } ?? "Wi-Fi ADB"

        if usb != nil && wifi != nil { return "Connected via USB + \(wifiKind)\(name)" }
        if usb != nil { return "Connected via USB\(name)" }
        if wifi != nil { return "Connected via \(wifiKind)\(name)" }
        if devices.contains(where: { $0.state == "unauthorized" }) { return "Tap “Allow” on your phone" }
        if !trustedDevices.isEmpty && autoReconnectEnabled { return "Reconnecting…" }
        return "Searching nearby…"
    }

    var mirroringLine: String? {
        guard isMirroring, let mirroringLabel else { return nil }
        var text = "Mirroring: \(mirroringLabel)"
        if let fps {
            text += " · \(fps.fps) fps"
            if fps.skipped > 0 { text += " (+\(fps.skipped) skipped)" }
        }
        return text
    }

    var menuBarSymbol: String {
        if recordingFile != nil { return "record.circle.fill" }
        if isMirroring { return "iphone.radiowaves.left.and.right" }
        if continuityConnected || !devices.filter(\.isReady).isEmpty {
            return "smartphone"
        }
        return "iphone.slash"
    }

    // MARK: Startup

    func start() {
        launchAtLogin = SMAppService.mainApp.status == .enabled

        let center = NotificationCenter.default
        center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AppState.shared.menuOpened() }
        }
        center.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AppState.shared.menuClosed() }
        }
        center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AppState.shared.githubUpdater.onAppForegrounded() }
        }

        startContinuityEcosystem()

        Task {
            await adb?.ensureOwnServer()
            await refresh()
        }
        connectQuickShare()
        applyQuickShare()

        if isFirstLaunch { showSetup() }
    }

    private func menuOpened() {
        launchAtLogin = SMAppService.mainApp.status == .enabled
        Task {
            await refresh()
            checkQualityIfNeeded()
            await readBatteryIfNeeded()
        }
        refreshTimer?.invalidate()
        let timer = Timer(timeInterval: 3, repeats: true) { _ in
            Task { @MainActor in
                await AppState.shared.refresh()
                AppState.shared.checkQualityIfNeeded()
                await AppState.shared.readBatteryIfNeeded()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        refreshTimer = timer
    }

    private func menuClosed() {
        refreshTimer?.invalidate()
        refreshTimer = nil
    }

    func refresh() async {
        if let adb {
            devices = await adb.devices()
            await syncUSBContinuityTunnelIfNeeded()
        }
        macRouterIP = MacNetwork.wifiRouterIP()
        updateShareExtensionSnapshot()
    }

    // MARK: Screen Mirroring (Zero-ADB Default + Optional scrcpy Power-User Mode)

    func mirror(startApp: String? = nil) {
        if startApp == nil, continuityConnected {
            mirrorZeroAdb()
            return
        }
        mirrorViaScrcpy(startApp: startApp)
    }

    func mirrorZeroAdb() {
        let targetId = activeContinuityDevice?.deviceId
        let peerName = activeContinuityPeerName ?? "Android Phone"
        ZeroAdbMirrorWindowController.shared.show(
            receiver: zeroAdbMirror,
            deviceName: peerName,
            onSwitchToScrcpy: { [weak self] in
                self?.mirrorViaScrcpy(startApp: nil)
            },
            onDropFiles: { [weak self] urls in
                self?.sendFilesViaContinuity(urls)
            },
            onDragOutFileURL: { [weak self] in
                guard let self else { return nil }
                for job in self.transferJobs where job.direction == .inbound {
                    if case .completed(let urls) = job.status, let first = urls.first {
                        return first
                    }
                }
                return nil
            }
        )
        zeroAdbMirror.startMirrorSession(deviceId: targetId)
    }

    func mirrorViaScrcpy(startApp: String? = nil) {
        guard !isMirroring, !isBusy else { return }
        Task { await mirrorNow(startApp: startApp) }
    }

    private func mirrorNow(startApp: String?) async {
        defer { if !isMirroring { recordingWanted = false } }
        guard let adb, scrcpyURL != nil else { return show(.toolsMissing) }
        busyMessage = "Connecting to Android display…"
        defer { busyMessage = nil }

        var found = await adb.devices()
        macRouterIP = MacNetwork.wifiRouterIP()
        var target = pickDevice(from: found)

        var reconnectOutput = ""
        if target == nil {
            for ip in reconnectAddresses() {
                busyMessage = "Reconnecting Wireless ADB (\(ip))…"
                reconnectOutput = await adb.connect(ip: ip, port: wirelessPort).output
                try? await Task.sleep(for: .milliseconds(500))
                found = await adb.devices()
                target = pickDevice(from: found)
                if target != nil { break }
            }
        }
        if target == nil, await adb.mdnsServices().contains(where: { $0.kind == .connect }) {
            busyMessage = "Waiting for Wireless ADB mDNS…"
            for _ in 0..<8 where target == nil {
                try? await Task.sleep(for: .milliseconds(500))
                found = await adb.devices()
                target = pickDevice(from: found)
            }
        }
        devices = found

        guard let target else {
            if found.contains(where: { $0.state == "unauthorized" }) { return show(.unauthorized()) }
            return show(.phoneNotFound(details: reconnectOutput))
        }

        let settings = await streamSettings(for: target)
        await launch(settings, on: target, safeMode: encoderTweaksRejected.contains(encoderKey(target)),
                     startApp: startApp)
    }

    private func reconnectAddresses() -> [String] {
        var addresses: [String] = []
        if continuityTransport == .wifi, Validation.isPrivateLANIPv4(continuityPeerHost) {
            addresses.append(continuityPeerHost)
        }
        let hotspotIP = lastWasHotspot ? macRouterIP : nil
        if let hotspotIP, !addresses.contains(hotspotIP) { addresses.append(hotspotIP) }
        if let savedIP, !addresses.contains(savedIP) { addresses.append(savedIP) }
        return addresses
    }

    /// Automatic preference for USB when both USB and Wi-Fi transports are available!
    func pickDevice(from list: [Device]) -> Device? {
        let ready = list.filter(\.isReady)
        if let usb = ready.first(where: { $0.connection == .usb }) { return usb }
        return ready.first { device in
            device.connection == .wifi &&
            (Validation.privateHostPort(device.serial) != nil || device.serial.contains("._adb-tls-connect._tcp"))
        }
    }

    private func streamSettings(for target: Device) async -> StreamSettings {
        switch preset {
        case .best:       return .best
        case .smooth:     return .smooth
        case .lowLag:     return .dataSaver
        case .lowLatency: return .lowLatency()
        case .auto:
            if target.connection == .usb {
                var settings = StreamSettings.best
                settings.label = "Auto → Best (USB)"
                return settings
            }
            busyMessage = "Measuring Wi-Fi quality…"
            if await recentQuality(for: target)?.rating == .poor {
                return .lowLatency(bitRate: "2M", label: "Auto → Low latency, 2 Mbps")
            }
            return .lowLatency(label: "Auto → Low latency (Wi-Fi)")
        }
    }

    private func encoderKey(_ device: Device) -> String { device.model ?? device.serial }

    private func hardwareEncoder(for target: Device) async -> String? {
        let key = encoderKey(target)
        if let cached = encoderCache[key] { return cached }
        guard let adb, let scrcpyURL else { return nil }
        busyMessage = "Detecting hardware H.264 encoder…"
        let result = await ProcessRunner.run(scrcpyURL, ["-s", target.serial, "--list-encoders"],
                                             environment: adb.environment, timeout: 20)
        let name = ScrcpyOutput.hardwareH264Encoder(in: result.combinedOutput)
        encoderCache[key] = .some(name)
        return name
    }

    private func launch(_ settings: StreamSettings, on target: Device, safeMode: Bool,
                        startApp: String? = nil) async {
        guard let adb, let scrcpyURL else { return show(.toolsMissing) }

        var encoder: String?
        if settings.wantsHardwareEncoder && !safeMode {
            encoder = await hardwareEncoder(for: target)
        }

        let friendlyName = activeContinuityPeerName ?? target.displayName
        var arguments = MirrorOptions.basics(serial: target.serial, deviceName: friendlyName)
        arguments += settings.scrcpyArguments(hardwareEncoder: encoder, safeMode: safeMode)
        let recording = recordingWanted ? Self.newCaptureFile(in: .moviesDirectory, prefix: "DroidLink Recording",
                                                              ending: "mp4") : nil
        let options = MirrorOptions(pocketMode: pocketMode, stayAwake: stayAwake, realKeyboard: realKeyboard,
                                    audio: audio, showFPS: showFPS, overWiFi: target.connection == .wifi,
                                    alwaysOnTop: alwaysOnTop, recordTo: recording?.path, startApp: startApp)
        arguments += options.arguments

        do {
            fps = nil
            try scrcpy.start(executable: scrcpyURL, arguments: arguments, environment: adb.environment,
                             onLine: { line in
                                 guard let reading = ScrcpyOutput.fps(in: line) else { return }
                                 DispatchQueue.main.async {
                                     MainActor.assumeIsolated {
                                         AppState.shared.fps = FPSReading(fps: reading.fps, skipped: reading.skipped)
                                     }
                                 }
                             },
                             onExit: { [weak self] exitCode, output, stoppedByUser in
                                 self?.mirroringEnded(exitCode: exitCode, output: output, stoppedByUser: stoppedByUser)
                             })
            isMirroring = true
            mirroringInPocketMode = options.pocketMode
            mirroringOnTop = options.alwaysOnTop
            recordingFile = recording
            mirroredSerial = target.serial
            mirroringLabel = settings.label + (safeMode && settings.usesEncoderTweaks(hardwareEncoder: nil) ? " – safe mode" : "")
            lastError = nil
            currentLaunch = (settings, target, !safeMode && settings.usesEncoderTweaks(hardwareEncoder: encoder), Date(),
                             startApp)
            startPocketGuard(for: target)
        } catch {
            recordingWanted = false
            show(FriendlyError(title: "Couldn't launch scrcpy.",
                               advice: "Ensure scrcpy is bundled or installed via Homebrew (`brew install scrcpy`).",
                               details: error.localizedDescription))
        }
    }

    private func mirroringEnded(exitCode: Int32, output: String, stoppedByUser: Bool) {
        isMirroring = false
        mirroringInPocketMode = false
        mirroringOnTop = false
        finishRecording()
        mirroredSerial = nil
        mirroringLabel = nil
        fps = nil
        let launched = currentLaunch
        currentLaunch = nil
        pocketGuard?.cancel()
        pocketGuard = nil

        if let again = relaunchAfterStop {
            relaunchAfterStop = nil
            Task {
                await launch(again.settings, on: again.target,
                             safeMode: encoderTweaksRejected.contains(encoderKey(again.target)), startApp: again.startApp)
            }
            return
        }

        if !stoppedByUser && exitCode != 0 {
            if let launched, launched.usedTweaks,
               Date().timeIntervalSince(launched.startedAt) < 20,
               ScrcpyOutput.looksLikeEncoderError(output) {
                encoderTweaksRejected.insert(encoderKey(launched.target))
                Task { await launch(launched.settings, on: launched.target, safeMode: true, startApp: launched.startApp) }
                return
            }
            recordingWanted = false
            // Auto-reconnect mirroring once if connection briefly blipped and autoReconnectEnabled is ON!
            if autoReconnectEnabled, exitCode == 2, let launched {
                Task {
                    try? await Task.sleep(for: .seconds(2))
                    let fresh = await adb?.devices() ?? []
                    if let nextTarget = pickDevice(from: fresh) {
                        await launch(launched.settings, on: nextTarget,
                                     safeMode: encoderTweaksRejected.contains(encoderKey(nextTarget)),
                                     startApp: nil)
                        return
                    }
                    show(.fromScrcpy(exitCode: exitCode, output: output))
                }
                return
            }
            show(.fromScrcpy(exitCode: exitCode, output: output))
        }
        recordingWanted = false
        Task { await refresh() }
    }

    func stopMirroring() {
        relaunchAfterStop = nil
        scrcpy.stop(grace: stopGrace)
    }

    func restartMirror(startApp: String? = nil) {
        guard isMirroring, let launched = currentLaunch else { return }
        relaunchAfterStop = (launched.settings, launched.target, startApp)
        scrcpy.stop(grace: stopGrace)
    }

    private var stopGrace: TimeInterval { recordingFile == nil ? 3 : 15 }

    // MARK: Screen Recording

    func startRecording() {
        guard !recordingWanted else { return }
        recordingWanted = true
        if isMirroring { restartMirror() } else { mirror() }
    }

    func stopRecording() {
        guard recordingWanted else { return }
        recordingWanted = false
        restartMirror()
    }

    private func finishRecording() {
        guard let file = recordingFile else { return }
        recordingFile = nil
        let size = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
        if let size, size > 0 {
            lastCapture = file
        } else if size == 0 {
            try? FileManager.default.removeItem(at: file)
        }
    }

    static func newCaptureFile(in folder: FileManager.SearchPathDirectory, prefix: String, ending: String,
                               now: Date = Date()) -> URL? {
        guard let directory = FileManager.default.urls(for: folder, in: .userDomainMask).first else { return nil }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return freeCaptureFile(in: directory, prefix: prefix, ending: ending, now: now)
    }

    static func freeCaptureFile(in directory: URL, prefix: String, ending: String, now: Date = Date()) -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let base = "\(prefix) \(formatter.string(from: now))"
        var candidate = directory.appendingPathComponent("\(base).\(ending)")
        var number = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = directory.appendingPathComponent("\(base) (\(number)).\(ending)")
            number += 1
        }
        return candidate
    }

    // MARK: Pocket Mode Guard

    private func startPocketGuard(for target: Device) {
        pocketGuard?.cancel()
        pocketGuard = nil
        guard mirroringInPocketMode, let adb else { return }
        pocketGuard = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                guard let self, !Task.isCancelled, self.isMirroring, self.mirroringInPocketMode else { return }
                let awake = await adb.isAwake(serial: target.serial)
                guard !Task.isCancelled else { return }
                if awake == false {
                    self.phoneWasPutToSleepInPocketMode()
                    return
                }
            }
        }
    }

    private func phoneWasPutToSleepInPocketMode() {
        let now = Date()
        pocketWakeUps = pocketWakeUps.filter { now.timeIntervalSince($0) < 120 } + [now]
        guard pocketWakeUps.count <= 3 else { return }
        restartMirror()
    }

    // MARK: Windows & Launch at Login

    func showDashboard() { DashboardWindowController.shared.show() }
    func showFiles()     { FilesWindowController.shared.show() }
    func showPairing()   { PairingWindowController.shared.show() }
    func showSetup()     { SetupWindowController.shared.show() }

    static let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "3.1.0"

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            show(FriendlyError(title: "Couldn’t update Launch at Login.",
                               advice: "Ensure DroidLink.app is installed in /Applications, or check System Settings → General → Login Items.",
                               details: error.localizedDescription))
        }
        if SMAppService.mainApp.status == .requiresApproval {
            SMAppService.openSystemSettingsLoginItems()
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    func show(_ error: FriendlyError) {
        lastError = error
        busyMessage = nil
        error.present()
    }

    func showLastErrorDetails() {
        guard let lastError else { return }
        FriendlyError.showDetails(lastError.details.isEmpty
                                  ? "\(lastError.title)\n\n\(lastError.advice)"
                                  : lastError.details)
    }

    func showScrcpyOutput() {
        FriendlyError.showDetails(scrcpy.recentOutput)
    }

    func cleanupForQuit() {
        reconnectTimer?.invalidate()
        reconnectTimer = nil
        usbMonitor.stop()
        networkPathMonitor.stop()
        privacyShield.cancelClipboardAutoExpire()
        for (_, cont) in pendingVfsListRequests {
            cont.resume(returning: nil)
        }
        pendingVfsListRequests.removeAll()
        clipboardManager.stopMonitoring()
        bleProximityEngine.stop()
        wirelessVfs.stopFileProviderCommandBridge()
        quickShareSender.stopDiscovery()
        quickShareSender.cancelActiveTransfer()
        parallelChunkedTransfer.stopServer()
        if virtualAvBridge.isStreaming {
            virtualAvBridge.stopStream(deviceId: activeContinuityDevice?.deviceId ?? "")
        }
        universalControl.stop(notifyPeer: false)
        sidecarDisplay.stopSession(notifyPeer: false)
        macRemoteDesktop.cleanupForQuit()
        contextAutomation.stopObservingConferenceApps()
        biometricAuthServer.stop()
        localIpcBridge.stop()
        webCompanion.stop()
        systemSyncV2.stopMonitoring()
        reverseAudioStreamer.stopStreaming(notifyPeer: false)
        githubUpdater.cancelDownload()
        ActiveCallHudPanelController.shared.dismiss()
        discovery.stop()
        transferEngine.stop()
        sessionManager.stopAndWait()
        scrcpy.stopAndWait(grace: recordingFile == nil ? 2 : 8)
        finishRecording()
        FileBrowser.shared.transfers.cancel()
        quickShare.stopAndWait()

        if let serial = forwardedUSBSerial, let adb {
            adb.removeForwardBlocking(localPort: DroidLinkProtocol.usbForwardedControlPort, serial: serial)
            adb.removeForwardBlocking(localPort: DroidLinkProtocol.usbForwardedTransferPort, serial: serial)
        }

        guard autoDisableWirelessOnQuit, let adb else { return }
        let current = adb.devicesBlocking()
        guard current.contains(where: { $0.connection == .wifi }) else { return }

        let announced = ADB.parseMDNSServices(adb.runBlocking(["mdns", "services"], timeout: 3).stdout)
        let paired = Set(announced.filter { $0.kind == .connect }.map { "\($0.ip):\($0.port)" })
        let plan = Self.wirelessOffPlan(current, pairedAddresses: paired, savedIP: nil, port: wirelessPort)
        for command in plan.phone.map(\.arguments) + plan.disconnect {
            _ = adb.runBlocking(command)
        }
    }
}
