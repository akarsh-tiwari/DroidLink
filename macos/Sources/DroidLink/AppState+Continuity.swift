import AppKit
import Foundation

extension AppState {

    func startContinuityEcosystem() {
        notificationManager.configure()
        wireContinuityCallbacks()

        transferEngine.startServer()
        sessionManager.startServer()
        discovery.start()
        clipboardManager.startMonitoring()

        refreshPairingQR()
        updateShareExtensionSnapshot()

        // Listen for Finder Share Extension (`DroidLinkShareExtension.appex`) spool jobs!
        DistributedNotificationCenter.default().addObserver(
            forName: ShareExtensionIPC.notificationName,
            object: nil,
            queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                AppState.shared.processQueuedShareExtensionJobs()
            }
        }
        processQueuedShareExtensionJobs()

        // Periodic USB detection + automatic reconnection loop (runs every 6s with backoff).
        reconnectTimer?.invalidate()
        let timer = Timer(timeInterval: 6.0, repeats: true) { _ in
            Task { @MainActor in
                await AppState.shared.autoReconnectTick()
            }
        }
        timer.tolerance = 1.5
        RunLoop.main.add(timer, forMode: .common)
        reconnectTimer = timer
    }

    private func wireContinuityCallbacks() {
        transferEngine.onListening = { port in
            MainActor.assumeIsolated {
                AppState.shared.sessionManager.setTransferPort(Int(port))
                AppState.shared.refreshPairingQR()
            }
        }
        transferEngine.sendControlOffer = { offer in
            MainActor.assumeIsolated {
                AppState.shared.sessionManager.send(type: .transferOffer, payload: offer)
            }
        }
        transferEngine.sendControlDecision = { decision in
            MainActor.assumeIsolated {
                AppState.shared.sessionManager.send(
                    type: decision.accepted ? .transferAccept : .transferReject,
                    payload: decision
                )
            }
        }
        transferEngine.sendControlCancel = { cancel in
            MainActor.assumeIsolated {
                AppState.shared.sessionManager.send(type: .transferCancel, payload: cancel)
            }
        }
        transferEngine.sendControlComplete = { done in
            MainActor.assumeIsolated {
                AppState.shared.sessionManager.send(type: .transferComplete, payload: done)
            }
        }
        transferEngine.onJobUpdated = { job in
            MainActor.assumeIsolated {
                AppState.shared.upsertTransferJob(job)
            }
        }

        discovery.onPeersChanged = { peers in
            MainActor.assumeIsolated {
                AppState.shared.discoveredPeers = peers
                AppState.shared.tryAutoConnectDiscoveredTrustedPeer()
            }
        }

        clipboardManager.onLocalClipboardChanged = { payload in
            MainActor.assumeIsolated {
                guard AppState.shared.continuityConnected, AppState.shared.clipboardSyncEnabled else { return }
                AppState.shared.sessionManager.send(type: .clipboardUpdate, payload: payload)
            }
        }

        notificationManager.onReplyNotification = { key, replyText in
            MainActor.assumeIsolated {
                AppState.shared.replyToNotification(notifKey: key, text: replyText)
            }
        }
        notificationManager.onDismissNotification = { key in
            MainActor.assumeIsolated {
                AppState.shared.dismissNotification(notifKey: key)
            }
        }
        notificationManager.onCallAction = { callId, action in
            MainActor.assumeIsolated {
                AppState.shared.performCallAction(callId: callId, action: action)
            }
        }
        notificationManager.onSmsReply = { smsReply in
            MainActor.assumeIsolated {
                AppState.shared.sendSmsReply(smsReply)
            }
        }

        var cb = DroidLinkSessionManager.Callbacks()
        cb.onListening = { port in
            MainActor.assumeIsolated {
                AppState.shared.continuityPort = Int(port)
                AppState.shared.refreshPairingQR()
            }
        }
        cb.onConnected = { device, transport, peerHost in
            MainActor.assumeIsolated {
                let s = AppState.shared
                s.continuityConnected = true
                s.activeContinuityDevice = device
                s.continuityTransport = transport
                s.continuityPeerHost = peerHost
                s.continuityStatusError = nil
                s.reconnectBackoffSteps = 0
                s.trustedDevices = s.keychain.loadTrustedDevices()
                s.updateShareExtensionSnapshot()
                s.processQueuedShareExtensionJobs()
            }
        }
        cb.onDisconnected = {
            MainActor.assumeIsolated {
                let s = AppState.shared
                s.continuityConnected = false
                s.activeContinuityDevice = nil
                s.continuityTransport = nil
                s.continuityPeerHost = ""
                s.continuityLatencyMs = nil
                s.updateShareExtensionSnapshot()
            }
        }
        cb.onPairingPrompt = { prompt in
            MainActor.assumeIsolated {
                AppState.shared.pendingPairingPrompt = prompt
                DashboardWindowController.shared.show(selecting: .devices)
            }
        }
        cb.onPairingFailed = { message in
            MainActor.assumeIsolated {
                AppState.shared.continuityStatusError = message
            }
        }
        cb.onLatencyMs = { rtt in
            MainActor.assumeIsolated { AppState.shared.continuityLatencyMs = rtt }
        }
        cb.onBattery = { payload in
            MainActor.assumeIsolated {
                let s = AppState.shared
                let bat = PhoneBattery(
                    percent: payload.percent,
                    charging: payload.isCharging,
                    full: payload.isFull,
                    temperature: payload.temperatureC
                )
                s.battery = bat
                if s.lowBatteryAlertsEnabled {
                    s.notificationManager.checkLowBatteryWarning(
                        bat,
                        deviceName: s.activeContinuityPeerName ?? "Android Phone"
                    )
                }
            }
        }
        cb.onClipboard = { clip in
            MainActor.assumeIsolated {
                let s = AppState.shared
                guard s.clipboardSyncEnabled else { return }
                s.clipboardManager.applyRemoteUpdate(clip)
            }
        }
        cb.onNotificationPost = { item in
            MainActor.assumeIsolated {
                let s = AppState.shared
                s.mirroredNotifications.removeAll { $0.notifKey == item.notifKey }
                s.mirroredNotifications.insert(item, at: 0)
                if s.mirroredNotifications.count > 100 {
                    s.mirroredNotifications.removeLast(s.mirroredNotifications.count - 100)
                }
                if s.notificationSyncEnabled {
                    s.notificationManager.postAndroidNotification(item)
                }
            }
        }
        cb.onNotificationDismiss = { key in
            MainActor.assumeIsolated {
                let s = AppState.shared
                s.mirroredNotifications.removeAll { $0.notifKey == key }
                s.notificationManager.removeAndroidNotification(notifKey: key)
            }
        }
        cb.onCallEvent = { call in
            MainActor.assumeIsolated {
                let s = AppState.shared
                if call.state == .ringing || call.state == .ongoing {
                    s.activeCall = call
                } else if s.activeCall?.callId == call.callId {
                    s.activeCall = nil
                }
                s.recentCalls.removeAll { $0.callId == call.callId }
                s.recentCalls.insert(call, at: 0)
                if s.recentCalls.count > 50 { s.recentCalls.removeLast() }
                if s.callAndSmsAlertsEnabled {
                    s.notificationManager.postCallAlert(call)
                }
            }
        }
        cb.onSmsEvent = { sms in
            MainActor.assumeIsolated {
                let s = AppState.shared
                s.recentSms.removeAll { $0.messageId == sms.messageId }
                s.recentSms.insert(sms, at: 0)
                if s.recentSms.count > 50 { s.recentSms.removeLast() }
                if s.callAndSmsAlertsEnabled {
                    s.notificationManager.postSmsAlert(sms)
                }
            }
        }
        cb.onTransferOffer = { offer, _ in
            MainActor.assumeIsolated {
                AppState.shared.transferEngine.handleInboundOffer(offer, autoAcceptTrusted: true)
            }
        }
        cb.onTransferDecision = { decision in
            MainActor.assumeIsolated {
                let s = AppState.shared
                s.transferEngine.handlePeerDecision(decision, usbActive: s.continuityTransport == .usb)
            }
        }
        cb.onTransferCancel = { cancel in
            MainActor.assumeIsolated {
                AppState.shared.transferEngine.handleRemoteCancel(cancel)
            }
        }
        cb.onUrlShare = { shared in
            MainActor.assumeIsolated {
                guard let url = Validation.safeWebURL(shared.url) else { return }
                AppState.shared.currentLocalActivity = ShareExtensionIPC.publishLocalWebActivity(url: url, title: shared.title)
                NSWorkspace.shared.open(url)
            }
        }
        cb.onTextShare = { shared in
            MainActor.assumeIsolated {
                guard !shared.text.isEmpty, shared.text.utf8.count <= 512 * 1024 else { return }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(shared.text, forType: .string)
            }
        }
        sessionManager.callbacks = cb
    }

    // MARK: QR Pairing & Device Management

    func refreshPairingQR() {
        let ip = MacNetwork.localLANIPv4Addresses().first ?? "192.168.1.2"
        localMacLANIP = ip
        do {
            let identity = try keychain.ensureIdentity()
            let token = sessionManager.rotateQRToken()
            droidLinkPairingPIN = sessionManager.currentPairingPIN
            let uri = DroidLinkPairingURI(
                deviceId: keychain.localDeviceId,
                deviceName: QuickShareReceiver.macName(),
                ip: ip,
                controlPort: continuityPort,
                transferPort: transferEngine.port,
                certFingerprint: identity.fingerprint,
                token: token
            )
            droidLinkPairingURI = uri.uriString
            continuityStatusError = nil
        } catch {
            continuityStatusError = "Mac TLS Identity Error: \(error.localizedDescription)"
        }
    }

    func respondToPairingPrompt(_ prompt: PendingPairingRequest, accept: Bool) {
        if pendingPairingPrompt?.id == prompt.id {
            pendingPairingPrompt = nil
        }
        sessionManager.answerPairing(requestId: prompt.id, accept: accept)
        trustedDevices = keychain.loadTrustedDevices()
    }

    func pairWithDiscoveredPeer(_ peer: DiscoveredDroidLinkPeer) {
        continuityStatusError = nil
        sessionManager.connectToBonjourEndpoint(peer, initiatePairing: true)
    }

    func disconnectContinuity() {
        sessionManager.disconnectActive()
    }

    func revokeTrustedDevice(_ device: TrustedAndroidDevice) {
        sessionManager.revokeAndDisconnect(deviceId: device.deviceId)
        trustedDevices = keychain.loadTrustedDevices()
    }

    // MARK: USB Automatic Preference & Reconnection

    func syncUSBContinuityTunnelIfNeeded() async {
        guard let adb else { return }
        if let usb = devices.first(where: { $0.connection == .usb && $0.isReady }) {
            if forwardedUSBSerial != usb.serial {
                let ok1 = await adb.forward(
                    localPort: DroidLinkProtocol.usbForwardedControlPort,
                    remotePort: Int(DroidLinkProtocol.defaultControlPort),
                    serial: usb.serial
                )
                let ok2 = await adb.forward(
                    localPort: DroidLinkProtocol.usbForwardedTransferPort,
                    remotePort: Int(DroidLinkProtocol.defaultTransferPort),
                    serial: usb.serial
                )
                if ok1 && ok2 {
                    forwardedUSBSerial = usb.serial
                }
            }
            // Prefer USB over Wi-Fi whenever USB is ready and we have at least one trusted device!
            if !trustedDevices.isEmpty, continuityTransport != .usb {
                sessionManager.connectToUSB()
            }
        } else if let stale = forwardedUSBSerial {
            forwardedUSBSerial = nil
            await adb.removeForward(localPort: DroidLinkProtocol.usbForwardedControlPort, serial: stale)
            await adb.removeForward(localPort: DroidLinkProtocol.usbForwardedTransferPort, serial: stale)
        }
    }

    private func autoReconnectTick() async {
        if let adb {
            devices = await adb.devices()
            await syncUSBContinuityTunnelIfNeeded()
        }
        guard autoReconnectEnabled, !continuityConnected else { return }
        trustedDevices = keychain.loadTrustedDevices()
        guard !trustedDevices.isEmpty else { return }

        // 1. Prefer USB if plugged in
        if forwardedUSBSerial != nil {
            sessionManager.connectToUSB()
            return
        }

        // 2. Try Bonjour discovered trusted peer
        if tryAutoConnectDiscoveredTrustedPeer() { return }

        // 3. Exponential-backoff direct reconnect to lastKnownIP
        reconnectBackoffSteps = min(reconnectBackoffSteps + 1, 6)
        if reconnectBackoffSteps <= 2 || reconnectBackoffSteps % 2 == 0 {
            for trusted in trustedDevices {
                if let ip = trusted.lastKnownIP, Validation.isPrivateLANIPv4(ip) {
                    sessionManager.connectToPeer(host: ip, port: trusted.controlPort, initiatePairing: false)
                    break
                }
            }
        }
    }

    @discardableResult
    private func tryAutoConnectDiscoveredTrustedPeer() -> Bool {
        guard autoReconnectEnabled, !continuityConnected else { return false }
        let trustedIds = Set(trustedDevices.map(\.deviceId))
        if let match = discoveredPeers.first(where: { trustedIds.contains($0.deviceId) }) {
            sessionManager.connectToBonjourEndpoint(match, initiatePairing: false)
            return true
        }
        return false
    }

    // MARK: Actions: Files, URLs, Text, Notifications, Calls, SMS

    func sendFilesViaContinuity(_ urls: [URL]) {
        let valid = urls.filter(\.isFileURL)
        guard !valid.isEmpty else { return }

        if continuityConnected, let peer = activeContinuityDevice {
            let host = continuityTransport == .usb ? "127.0.0.1" : continuityPeerHost
            let port = continuityTransport == .usb ? DroidLinkProtocol.usbForwardedTransferPort : peer.transferPort
            transferEngine.startOutbound(urls: valid, peerName: peer.name, peerHost: host, peerTransferPort: port)
            return
        }

        // Fallback to ADB push into /sdcard/Download if USB/Wireless ADB is ready!
        if let adb, let phone = pickDevice(from: devices) {
            FileBrowser.shared.transfers.send(valid, into: .downloads, using: adb, serial: phone.serial)
            return
        }

        show(.phoneNotFound())
    }

    func retryTransferJob(_ job: ContinuityTransferJob) {
        guard job.canRetry else { return }
        sendFilesViaContinuity(job.sourceURLs)
    }

    func cancelTransferJob(_ job: ContinuityTransferJob) {
        transferEngine.cancelSession(job.id)
    }

    func sendURLToAndroid(_ rawURL: String, title: String? = nil) {
        guard let safe = Validation.safeWebURL(rawURL), continuityConnected else { return }
        sessionManager.send(type: .urlShare, payload: UrlSharePayload(url: safe.absoluteString, title: title))
    }

    func sendTextToAndroid(_ text: String, title: String? = nil) {
        guard !text.isEmpty, continuityConnected else { return }
        sessionManager.send(type: .textShare, payload: TextSharePayload(text: text, title: title))
    }

    func replyToNotification(notifKey: String, text: String) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, continuityConnected else { return }
        sessionManager.send(type: .notificationReply, payload: NotificationReplyPayload(notifKey: notifKey, replyText: clean))
    }

    func dismissNotification(notifKey: String) {
        mirroredNotifications.removeAll { $0.notifKey == notifKey }
        notificationManager.removeAndroidNotification(notifKey: notifKey)
        guard continuityConnected else { return }
        sessionManager.send(type: .notificationDismiss, payload: NotificationDismissPayload(notifKey: notifKey))
    }

    func performCallAction(callId: String, action: CallActionPayload.Action) {
        guard continuityConnected else { return }
        sessionManager.send(type: .callAction, payload: CallActionPayload(callId: callId, action: action))
        if action == .reject, activeCall?.callId == callId {
            activeCall = nil
        }
    }

    func sendSmsReply(_ reply: SmsReplyPayload) {
        guard !reply.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, continuityConnected else { return }
        sessionManager.send(type: .smsReply, payload: reply)
    }

    private func upsertTransferJob(_ job: ContinuityTransferJob) {
        if let idx = transferJobs.firstIndex(where: { $0.id == job.id }) {
            transferJobs[idx] = job
        } else {
            transferJobs.insert(job, at: 0)
        }
        if transferJobs.count > 40 {
            transferJobs.removeLast(transferJobs.count - 40)
        }
    }

    // MARK: Share Extension Spool Integration

    func updateShareExtensionSnapshot() {
        var list: [ShareExtensionIPC.ConnectedDeviceSnapshot] = []
        if continuityConnected, let dev = activeContinuityDevice {
            list.append(.init(id: dev.deviceId, name: dev.name, transport: continuityTransport?.rawValue ?? "Wi-Fi TLS"))
        } else if let adbDev = pickDevice(from: devices) {
            list.append(.init(id: adbDev.serial, name: adbDev.displayName, transport: adbDev.connection.rawValue))
        }
        ShareExtensionIPC.publishConnectedDevices(list)
    }

    func processQueuedShareExtensionJobs() {
        guard continuityConnected || pickDevice(from: devices) != nil else { return }
        let jobs = ShareExtensionIPC.drainQueuedJobs()
        for job in jobs {
            if !job.filePaths.isEmpty {
                let urls = job.filePaths.map { URL(fileURLWithPath: $0) }
                sendFilesViaContinuity(urls)
            }
            if let urlStr = job.sharedURL {
                sendURLToAndroid(urlStr)
            }
            if let txt = job.sharedText {
                sendTextToAndroid(txt)
            }
        }
    }
}
