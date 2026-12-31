import AppKit
import Combine
import DroidLinkCore
import Foundation
import SwiftUI

extension AppState {

    func startContinuityEcosystem() {
        // [FIX-6] Single UNUserNotificationCenterDelegate owned by NotificationSyncModule;
        // NotificationSyncManager registers categories without clobbering the delegate.
        notificationManager.configure(claimDelegate: false)
        notificationSyncV2.onUnhandledNotificationResponse = { [weak self] actionId, userInfo, userText in
            self?.notificationManager.handleLegacyCategoryResponse(
                actionIdentifier: actionId,
                userInfo: userInfo,
                userText: userText
            )
        }

        // [FIX-2] Synchronize DeviceTrustStore <-> DroidLinkKeychain bidirectionally.
        trustStore.attachKeychainSync(keychain)
        trustedDevices = keychain.loadTrustedDevices()

        // [FEAT-18] Wire Privacy Shield into Clipboard, Mirror, Session, and Transfer engines.
        clipboardManager.privacyShield = privacyShield
        let shield = privacyShield
        let lanOnlyProvider: @Sendable () -> Bool = {
            shield.isLanOnlyStrictModeActive
        }
        sessionManager.lanOnlyStrictModeProvider = lanOnlyProvider
        transferEngine.lanOnlyStrictModeProvider = lanOnlyProvider
        parallelChunkedTransfer.lanOnlyStrictModeProvider = lanOnlyProvider
        multiNetwork.lanOnlyStrictModeProvider = lanOnlyProvider
        privacyShield.$lanOnlyStrictMode
            .removeDuplicates()
            .sink { [weak self] enabled in
                self?.githubUpdater.onStrictModeChanged(enabled)
                self?.multiNetwork.refreshLocalInterfaces(publishToPeer: false)
            }
            .store(in: &updaterCancellables)
        privacyShield.onRemoteSessionRevoked = { [weak self] revokedDeviceId, reason in
            guard let self else { return }
            self.trustStore.unpair(deviceId: revokedDeviceId)
            self.keychain.revokeTrustedDevice(deviceId: revokedDeviceId)
            self.trustedDevices = self.keychain.loadTrustedDevices()
            self.trustResetRequired = true
            self.cancelReconnectTimer()
            if self.activeContinuityDevice?.deviceId == revokedDeviceId {
                self.sessionManager.disconnectActive()
            }
            self.flashHandoffFeedback("Session revoked by peer (\(reason))")
        }
        privacyShield.onMirrorBlackoutChanged = { [weak self] blackout, blur in
            self?.zeroAdbMirror.applyPrivacyShield(blackout: blackout, blur: blur)
        }
        zeroAdbMirror.onPrivacyBlackoutToggle = { [weak self] enabled in
            guard let self else { return }
            self.privacyShield.setMirrorPrivacyBlackout(
                enabled: enabled,
                deviceId: self.activeContinuityDevice?.deviceId
            )
        }

        // [FEAT-12] Bind Smart Eco Power Engine policy changes to Session heartbeat & BLE duty-cycling.
        ecoPower.onPolicyChanged = { [weak self] state, policy in
            guard let self else { return }
            self.sessionManager.updateHeartbeatInterval(ms: policy.heartbeatIntervalMs)
            self.bleProximityEngine.applyEcoPolicy(policy)
            self.diagnosticsHealth.recordEvent("Eco Power -> \(state.rawValue) (hb=\(policy.heartbeatIntervalMs)ms)")
        }

        // [FEAT-19] Bind ContinuityV3Manager & OfflineQueueCoordinator delivery handlers.
        continuityV3.offlineQueue = offlineQueue
        continuityV3.isConnectedProvider = { [weak self] in
            self?.continuityConnected ?? false
        }
        wireOfflineQueueHandlers()

        // [FIX-3] Wire Zero-ADB Wireless VFS browser into FileBrowser.shared.
        wireWirelessFileBrowser()

        // [FEAT-17] & [FEAT-22] Wire live permission probes and telemetry context for Diagnostics & Circuit-Breaker.
        wireDiagnosticsAndHealthProviders()

        wireContinuityCallbacks()

        transferEngine.startServer()
        parallelChunkedTransfer.startServer()
        zeroAdbMirror.startServerIfNeeded()
        wirelessVfs.startFileProviderCommandBridge()
        quickShareSender.onNearbyDevicesChanged = { [weak self] _ in
            self?.updateShareExtensionSnapshot()
        }
        quickShareSender.startDiscovery()
        screenshotAutoPush.onExtractText = { [weak self] record in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let result = await self.onDeviceOcr.extractText(fromFileURL: record.cachedFileURL, copyToClipboard: true),
                   !result.fullText.isEmpty {
                    self.flashHandoffFeedback("Live Text copied (\(result.fullText.count) chars)")
                }
            }
        }
        multiNetwork.refreshLocalInterfaces(publishToPeer: false)
        continuityV3.onCapturedScreenshot = { [weak self] url, _ in
            Task { @MainActor in
                self?.sendFilesViaContinuity([url])
            }
        }
        sessionManager.startServer()
        discovery.start()
        clipboardV2.privacyShield = privacyShield
        clipboardV2.autoSyncEnabled = clipboardSyncEnabled
        clipboardManager.startMonitoring()
        systemSyncV2.startMonitoring()
        webCompanion.start()
        if sudoUnlockEnabled {
            biometricAuthServer.start()
        }
        macroDeck.onToggleVirtualCam = { [weak self] in
            guard let self else { return false }
            if self.virtualAvBridge.isStreaming || self.virtualAvBridge.isConnecting {
                self.virtualAvBridge.stopStream(deviceId: self.activeContinuityDevice?.deviceId)
                return false
            } else if let devId = self.activeContinuityDevice?.deviceId {
                self.virtualAvBridge.startStream(deviceId: devId)
                return true
            }
            return false
        }
        macroDeck.onMediaCommand = { [weak self] command in
            guard let self else { return false }
            let targetId = self.activeContinuityDevice?.deviceId
            switch command {
            case "play_pause":
                self.mediaAndRemote.togglePlayPause(deviceId: targetId)
            default:
                self.mediaAndRemote.sendMediaCommand(deviceId: targetId, command: command)
            }
            return true
        }
        macroDeck.onScreenshotCaptured = { [weak self] url, _ in
            self?.sendFilesViaContinuity([url])
        }
        virtualMicDriverManager.attach(router: v2TransportRouter)
        trackpadReceiver.start()
        universalControl.targetDeviceIdProvider = { [weak self] in
            self?.activeContinuityDevice?.deviceId
        }
        universalControl.onCrossEdgeClipboardHandoff = { [weak self] enteringRemote in
            guard let self, enteringRemote, self.clipboardSyncEnabled else { return }
            if self.negotiatedProtocolVersion >= 2 || self.sessionManager.negotiatedCapabilities.isV2 {
                _ = self.clipboardV2.pushCurrentClipboardNow(
                    includeImages: self.clipboardImageSyncEnabled,
                    toDeviceId: self.activeContinuityDevice?.deviceId
                )
            } else {
                self.clipboardManager.pushCurrentClipboardNow()
            }
        }
        sidecarDisplay.targetDeviceIdProvider = { [weak self] in
            self?.activeContinuityDevice?.deviceId
        }
        macRemoteDesktop.targetDeviceIdProvider = { [weak self] in
            self?.activeContinuityDevice?.deviceId
        }
        macRemoteDesktop.lanOnlyStrictModeProvider = lanOnlyProvider
        macRemoteDesktop.onAuditEvent = { [weak self] category, summary, peerId in
            self?.privacyShield.recordAudit(category: category, summary: summary, peerDeviceId: peerId)
        }
        macRemoteDesktop.onActiveStateChanged = { [weak self] active in
            guard let self else { return }
            self.ecoPower.updateActiveStreamOrTransfer(active)
            self.bandwidthQos.setScreenMirrorActive(active || self.zeroAdbMirror.isStreaming)
        }
        macRemoteDesktop.onReverseAudioRequested = { [weak self] requested, peerId in
            guard let self else { return }
            if requested {
                let host = self.continuityPeerHost
                guard !host.isEmpty else { return }
                Task { @MainActor [weak self] in
                    await self?.reverseAudioStreamer.startStreaming(targetHost: host, peerDeviceId: peerId)
                }
            } else if self.reverseAudioStreamer.isStreaming {
                self.reverseAudioStreamer.stopStreaming(notifyPeer: true)
            }
        }
        macRemoteDesktop.onLaunchAtLoginChanged = { [weak self] enabled in
            self?.launchAtLogin = enabled
        }
        continuityScanner.onSendFileForMarkup = { [weak self] url, _ in
            self?.sendFilesViaContinuity([url])
        }
        contextAutomation.targetDeviceIdProvider = { [weak self] in
            self?.activeContinuityDevice?.deviceId
        }
        contextAutomation.isReverseAudioStreamingProvider = { [weak self] in
            self?.reverseAudioStreamer.isStreaming ?? false
        }
        contextAutomation.onSetReverseAudioPausedForCall = { [weak self] paused in
            self?.reverseAudioStreamer.setMuted(paused)
        }
        // [FEAT-20] Wire Pro Webcam Live Controls, Smart Bandwidth QoS, and Live Dictation.
        parallelChunkedTransfer.bandwidthQos = bandwidthQos
        virtualAvBridge.webcamLiveControl = webcamLiveControl
        let resolveLocalHostForPeer: () -> String? = { [weak self] in
            guard let self else { return nil }
            if self.continuityTransport == .usb {
                return "127.0.0.1"
            }
            let peerHost = self.continuityPeerHost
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
            if !self.localMacLANIP.isEmpty {
                return self.localMacLANIP
            }
            return localAddrs.first
        }
        virtualAvBridge.localHostForPeerProvider = resolveLocalHostForPeer
        zeroAdbMirror.localHostForPeerProvider = resolveLocalHostForPeer
        webcamLiveControl.targetDeviceIdProvider = { [weak self] in
            self?.activeContinuityDevice?.deviceId
        }
        virtualAvBridge.onStreamingStateChanged = { [weak self] streaming in
            self?.bandwidthQos.setWebcamStreamActive(streaming)
        }
        zeroAdbMirror.onStreamingStateChanged = { [weak self] streaming in
            self?.bandwidthQos.setScreenMirrorActive(streaming)
        }
        contextAutomation.onConferenceStateChanged = { [weak self] state in
            self?.bandwidthQos.setConferenceCallActive(state.isInConference, appName: state.appName)
        }
        smsAndCallV2.onCallStateChanged = { [weak self] devId, call in
            guard let self else { return }
            _ = self.contextAutomation.handlePhoneCallState(callId: call.callId, state: call.state)
            let isCallEnded = call.state == "idle" || call.state == "disconnected"
            self.bandwidthQos.setPhoneCallActive(!isCallEnded)
            if isCallEnded {
                self.callAudioHelper.resetForCallEnded()
                ActiveCallHudPanelController.shared.dismiss()
            } else {
                ActiveCallHudPanelController.shared.present(
                    smsAndCall: self.smsAndCallV2,
                    audioHelper: self.callAudioHelper,
                    deviceId: devId,
                    peerName: self.activeContinuityPeerName ?? "Android Phone"
                )
            }
        }
        contextAutomation.startObservingConferenceApps()
        instantHotspot.refreshWifiReachability()
        // [FEAT-8] & [FEAT-9] Wire Biometric sudo/SSH socket bridge & Local IPC / AppIntents service.
        biometricAuthServer.targetDeviceIdProvider = { [weak self] in
            self?.activeContinuityDevice?.deviceId
        }
        biometricAuthServer.peerCertificateProvider = { [weak self] devId in
            guard let self else { return nil }
            if let rec = self.trustStore.device(for: devId),
               let der = BiometricAuthCrypto.parseCertificateDER(fromPEM: rec.certPem) {
                return BiometricAuthSocketServer.PeerCertificateMaterial(
                    deviceId: rec.deviceId,
                    certificateDER: der,
                    sha256Fingerprint: rec.certFingerprint
                )
            }
            if let trusted = self.keychain.trustedDevice(byId: devId),
               let b64 = trusted.certDERBase64,
               let der = Data(base64Encoded: b64) {
                return BiometricAuthSocketServer.PeerCertificateMaterial(
                    deviceId: trusted.deviceId,
                    certificateDER: der,
                    sha256Fingerprint: trusted.certFingerprint.lowercased()
                )
            }
            return nil
        }
        biometricAuthServer.proximitySnapshotProvider = { [weak self] maxAgeMs in
            self?.proximityAutoLockManager.recentProximitySnapshot(maxAgeMs: maxAgeMs)
        }
        biometricAuthServer.onAuditEvent = { [weak self] category, summary, peerId in
            self?.privacyShield.recordAudit(category: category, summary: summary, peerDeviceId: peerId)
        }
        localIpcBridge.serviceProvider = self
        LocalIpcActionRouter.shared.provider = self
        localIpcBridge.start()
        if bleProximityEnabled {
            bleProximityEngine.start()
        }

        bleProximityEngine.onConfirmWifiHandoff = { [weak self] _, _ in
            Task { @MainActor in
                self?.executeChipkaoWifiHandoff()
            }
        }
        bleProximityEngine.onVerifiedPeerRssi = { [weak self] peerDeviceId, rssiDbm, nowMs in
            Task { @MainActor in
                self?.proximityAutoLockManager.ingestVerifiedPeerRssi(
                    peerDeviceId: peerDeviceId,
                    rssiDbm: rssiDbm,
                    nowMs: nowMs
                )
            }
        }
        clipboardV2.onServeLocalFileHandle = { [weak self] fileURL, peerDeviceId, transferId in
            Task { @MainActor in
                guard let self else { return }
                let useUsb = self.continuityTransport == .usb && self.forwardedUSBSerial != nil
                let lanCandidates = [self.continuityPeerHost, self.activeContinuityDevice?.lastKnownIP ?? ""]
                    .filter { !$0.isEmpty && $0 != "127.0.0.1" }
                let host = useUsb ? "127.0.0.1" : (lanCandidates.first ?? self.continuityPeerHost)
                if !host.isEmpty {
                    _ = self.parallelChunkedTransfer.sendFile(
                        url: fileURL,
                        peerDeviceId: peerDeviceId,
                        peerName: self.activeContinuityPeerName ?? "Android",
                        peerHost: host,
                        fallbackHosts: lanCandidates,
                        existingTransferId: transferId
                    )
                }
            }
        }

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

        // [OPT-2] Replace 2-second polling loop with zero-CPU event-driven IOKit USB + NWPathMonitor.
        usbMonitor.onUsbTopologyChanged = { [weak self] attached in
            Task { @MainActor [weak self] in
                await self?.handleUsbTopologyChanged(attached: attached)
            }
        }
        usbMonitor.start()

        networkPathMonitor.onNetworkPathChanged = { [weak self] snapshot in
            Task { @MainActor [weak self] in
                self?.handleNetworkPathChanged(snapshot)
            }
        }
        networkPathMonitor.start()

        // Immediately wake reconnect backoff when Mac wakes from system or display sleep.
        let wsCenter = NSWorkspace.shared.notificationCenter
        for wakeName in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
            wsCenter.addObserver(forName: wakeName, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated {
                    let s = AppState.shared
                    guard !s.continuityConnected, s.autoReconnectEnabled, !s.trustResetRequired else { return }
                    s.trustedDevices = s.keychain.loadTrustedDevices()
                    guard !s.trustedDevices.isEmpty else { return }
                    s.reconnectBackoffSteps = 0
                    s.nextReconnectProbeAt = .distantPast
                    s.discovery.triggerBurstDiscovery(reason: "system_wake")
                    s.scheduleEventDrivenReconnectProbeIfNeeded(immediate: true)
                }
            }
        }

        // Trigger initial 15s burst discovery and schedule one-shot reconnect probe only if trusted peers exist.
        discovery.triggerBurstDiscovery(reason: "launch")
        if !trustedDevices.isEmpty {
            scheduleEventDrivenReconnectProbeIfNeeded(immediate: true)
        }
        githubUpdater.onAppForegrounded()
    }

    private func wireOfflineQueueHandlers() {
        offlineQueue.onDeliverFile = { [weak self] fileURL, _, entry in
            guard let self, self.continuityConnected else {
                throw NSError(domain: "DroidLink.OfflineQueue", code: 10, userInfo: [NSLocalizedDescriptionKey: "Peer disconnected"])
            }
            self.sendFilesViaContinuity([fileURL])
            return entry.sha256Hex
        }
        offlineQueue.onDeliverLink = { [weak self] link, peerDeviceId, entry in
            guard let self, self.continuityConnected else {
                throw NSError(domain: "DroidLink.OfflineQueue", code: 11, userInfo: [NSLocalizedDescriptionKey: "Peer disconnected"])
            }
            _ = self.continuityV3.sendBrowserTabHandoff(
                url: link.url,
                title: link.title,
                browserName: link.browserName,
                openImmediately: true,
                toDeviceId: peerDeviceId
            )
            return entry.sha256Hex
        }
        offlineQueue.onDeliverNote = { [weak self] note, _, entry in
            guard let self, self.continuityConnected else {
                throw NSError(domain: "DroidLink.OfflineQueue", code: 12, userInfo: [NSLocalizedDescriptionKey: "Peer disconnected"])
            }
            _ = self.quickNotes.upsertNote(
                noteId: note.noteId,
                title: note.title,
                bodyMarkdown: note.bodyMarkdown
            )
            return entry.sha256Hex
        }
        offlineQueue.onDeliverClipboard = { [weak self] text, _, entry in
            guard let self, self.continuityConnected else {
                throw NSError(domain: "DroidLink.OfflineQueue", code: 13, userInfo: [NSLocalizedDescriptionKey: "Peer disconnected"])
            }
            self.sendTextToAndroid(text)
            return entry.sha256Hex
        }
    }

    private func wireWirelessFileBrowser() {
        FileBrowser.shared.isContinuityConnectedProvider = { [weak self] in
            self?.continuityConnected ?? false
        }
        FileBrowser.shared.wirelessListFolder = { [weak self] folder in
            guard let self, self.continuityConnected else { return nil }
            guard let resp = await self.wirelessVfs.list(
                path: folder.path,
                toDeviceId: self.activeContinuityDevice?.deviceId
            ) else { return nil }
            return FolderListing.from(vfsResponse: resp)
        }
        FileBrowser.shared.wirelessFetchThumbnail = { [weak self] path in
            guard let self, self.continuityConnected else { return nil }
            return await self.wirelessVfs.thumbnail(
                path: path,
                toDeviceId: self.activeContinuityDevice?.deviceId
            )
        }
        FileBrowser.shared.wirelessCreateFolder = { [weak self] path in
            guard let self, self.continuityConnected else { return false }
            let res = await self.wirelessVfs.mkdir(path: path, toDeviceId: self.activeContinuityDevice?.deviceId)
            return res?.success ?? false
        }
        FileBrowser.shared.wirelessRenameItem = { [weak self] oldPath, newPath in
            guard let self, self.continuityConnected else { return false }
            let res = await self.wirelessVfs.rename(
                sourcePath: oldPath,
                destinationPath: newPath,
                toDeviceId: self.activeContinuityDevice?.deviceId
            )
            return res?.success ?? false
        }
        FileBrowser.shared.wirelessDeleteItems = { [weak self] paths in
            guard let self, self.continuityConnected else { return 0 }
            var count = 0
            for path in paths {
                let res = await self.wirelessVfs.delete(
                    path: path,
                    recursive: true,
                    moveToTrash: true,
                    toDeviceId: self.activeContinuityDevice?.deviceId
                )
                if res?.success == true { count += 1 }
            }
            return count
        }
        FileBrowser.shared.wirelessStageForQuickLook = { [weak self] item in
            guard let self, self.continuityConnected else { return nil }
            return await self.wirelessVfs.stageForQuickLook(
                remotePath: item.path,
                fileName: item.name,
                toDeviceId: self.activeContinuityDevice?.deviceId
            )
        }
        FileBrowser.shared.wirelessSendFiles = { [weak self] urls in
            self?.sendFilesViaContinuity(urls)
        }
        FileBrowser.shared.wirelessSendApk = { [weak self] urls in
            self?.sendFilesViaContinuity(urls)
        }
        FileBrowser.shared.wirelessPullFiles = { [weak self] items, destinationDir in
            guard let self, self.continuityConnected else { return 0 }
            let targetId = self.activeContinuityDevice?.deviceId
            var pulled = 0
            for item in items where !item.isFolder {
                let dest = destinationDir.appendingPathComponent(item.name)
                if await self.wirelessVfs.pullFile(remotePath: item.path, to: dest, toDeviceId: targetId) {
                    pulled += 1
                }
            }
            return pulled
        }
    }

    private func wireDiagnosticsAndHealthProviders() {
        diagnosticsHealth.cameraExtensionStatusProvider = { [weak self] in
            guard let self else { return .unavailable }
            switch self.cameraExtensionManager.status {
            case .active: return .granted
            case .failed: return .degraded
            default: return .needsSetup
            }
        }
        diagnosticsHealth.audioDriverStatusProvider = { [weak self] in
            guard let self else { return .unavailable }
            switch self.virtualMicDriverManager.status {
            case .active: return .granted
            case .failed: return .degraded
            default: return .needsSetup
            }
        }
        diagnosticsHealth.fileProviderStatusProvider = { [weak self] in
            guard let self else { return .unavailable }
            return self.continuityConnected ? .granted : .needsSetup
        }
        diagnosticsHealth.focusShortcutsStatusProvider = { [weak self] in
            guard let self else { return .unavailable }
            switch self.systemSyncV2.refreshFocusShortcutStatus() {
            case .ready: return .granted
            case .missing: return .needsSetup
            case .unavailable: return .unavailable
            case .unknown: return .needsSetup
            }
        }
        diagnosticsHealth.telemetryContextProvider = { [weak self] in
            guard let self else {
                return (0, EcoPowerState.activeSession.rawValue, EcoPowerProfile.balancedAuto.rawValue, false, 0, false, true)
            }
            return (
                self.trustedDevices.count,
                self.ecoPower.currentState.rawValue,
                self.ecoPower.selectedProfile.rawValue,
                self.bleProximityEnabled && (self.bleProximityEngine.isScanningActive || self.bleProximityEngine.isAdvertisingActive),
                self.offlineQueue.pendingCount,
                self.privacyShield.lanOnlyStrictMode,
                self.privacyShield.auditChainValid
            )
        }
    }

    func requestWirelessVfsListing(for folder: PhoneFolder) async -> FolderListing? {
        guard continuityConnected else { return nil }
        let requestId = UUID().uuidString
        let targetDeviceId = activeContinuityDevice?.deviceId
        let payload = FsListPayload(requestId: requestId, path: folder.path, includeHidden: false, limit: 250)

        return await withCheckedContinuation { continuation in
            pendingVfsListRequests[requestId] = continuation
            Task {
                try? await self.v2TransportRouter.send(type: .fsList, payload: payload, toDeviceId: targetDeviceId)
            }
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(8))
                if let timedOut = self?.pendingVfsListRequests.removeValue(forKey: requestId) {
                    timedOut.resume(returning: nil)
                }
            }
        }
    }

    private func wireContinuityCallbacks() {
        transferEngine.onListening = { port in
            MainActor.assumeIsolated {
                let s = AppState.shared
                s.sessionManager.setTransferPort(Int(port))
                s.syncDiscoveryPresence()
                s.refreshPairingQR()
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
                if job.direction == .inbound {
                    AirDropBannerManager.shared.presentOrUpdate(job)
                }
            }
        }

        discovery.onPeersChanged = { peers in
            MainActor.assumeIsolated {
                let s = AppState.shared
                s.discoveredPeers = peers
                s.nextReconnectProbeAt = .distantPast
                s.tryAutoConnectDiscoveredTrustedPeer()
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
                let s = AppState.shared
                s.continuityPort = Int(port)
                s.syncDiscoveryPresence()
                s.refreshPairingQR()
            }
        }
        cb.onPhaseChanged = { phase in
            MainActor.assumeIsolated {
                let s = AppState.shared
                if s.continuityConnected {
                    s.continuityPhase = .connected
                } else {
                    s.continuityPhase = phase
                }
            }
        }
        cb.onConnected = { device, transport, peerHost in
            MainActor.assumeIsolated {
                let s = AppState.shared
                s.continuityConnected = true
                s.continuityPhase = .connected
                s.activeContinuityDevice = device
                s.continuityTransport = (transport == .wifi && peerHost == s.macRouterIP) ? .hotspot : transport
                s.continuityPeerHost = peerHost
                s.trustResetRequired = false
                s.continuityStatusError = nil
                s.reconnectBackoffSteps = 0
                s.nextReconnectProbeAt = .distantPast
                // [OPT-2] Pause reconnect timer completely while connected so macOS App Nap activates cleanly!
                s.cancelReconnectTimer()
                // [OPT-4] Switch discovery to quiet connected standby (stops UDP broadcast floods).
                s.discovery.setConnectedStandby(true)
                // [OPT-5] Unify macOS clipboard onto V2 (`clipboard_push`) when V2 peer is connected; V1 fallback otherwise.
                s.clipboardV2.autoSyncEnabled = s.clipboardSyncEnabled
                let useV2Clipboard = s.sessionManager.negotiatedCapabilities.isV2 || s.negotiatedProtocolVersion >= 2
                if useV2Clipboard {
                    s.clipboardManager.isConnected = false
                    s.clipboardV2.isConnected = true
                    s.clipboardV2.startMonitoring()
                } else {
                    s.clipboardV2.isConnected = false
                    s.clipboardV2.stopMonitoring()
                    s.clipboardManager.isConnected = true
                }
                // [FEAT-12] Notify Smart Eco Power Engine of live peer reachability.
                s.ecoPower.updatePeerReachable(true)
                // [FEAT-17] Update live transport telemetry.
                s.diagnosticsHealth.updateLiveTelemetry(
                    transportMode: s.transportBadgeText,
                    rttMs: s.continuityLatencyMs.map(Double.init),
                    mtlsLabel: "mTLS 1.3 Pinned (\(device.name))"
                )
                s.diagnosticsHealth.recordEvent("Connected via \(transport.rawValue)")
                s.privacyShield.recordAudit(
                    category: "session_connect",
                    summary: "Authenticated mTLS 1.3 session via \(transport.rawValue)",
                    peerDeviceId: device.deviceId
                )
                s.trustedDevices = s.keychain.loadTrustedDevices()
                s.wirelessVfs.updateConnectedDevice(deviceId: device.deviceId, deviceName: device.name, connected: true)
                s.updateShareExtensionSnapshot()
                s.processQueuedShareExtensionJobs()
                // Populate Dashboard immediately upon connect with initial V2 state pulls.
                s.notificationSyncV2.requestSync(fromDeviceId: device.deviceId)
                s.notificationSyncV2.requestInstalledApps(fromDeviceId: device.deviceId, includeIcons: false)
                s.smsAndCallV2.refreshThreads(deviceId: device.deviceId)
                s.smsAndCallV2.requestCallHistory(deviceId: device.deviceId)
                s.clipboardV2.pushAllPinnedSnippets(toDeviceId: device.deviceId)
                s.quickNotes.requestFullSync(deviceId: device.deviceId)
                s.trackpadReceiver.start()
                // [FEAT-19] Flush offline queued files, notes & browser links automatically on reconnect.
                Task { @MainActor in
                    _ = await s.offlineQueue.flushQueue(forPeer: device.deviceId)
                }
            }
        }
        cb.onDisconnected = {
            MainActor.assumeIsolated {
                let s = AppState.shared
                s.continuityConnected = false
                s.trustedDevices = s.keychain.loadTrustedDevices()
                let shouldProbe = !s.trustedDevices.isEmpty && s.autoReconnectEnabled && !s.trustResetRequired
                s.continuityPhase = shouldProbe ? .probing : .disconnected
                s.activeContinuityDevice = nil
                s.continuityTransport = nil
                s.continuityPeerHost = ""
                s.continuityLatencyMs = nil
                s.reconnectBackoffSteps = 0
                s.nextReconnectProbeAt = Date().addingTimeInterval(1.5)
                s.negotiatedProtocolVersion = 1
                s.negotiatedCapabilities = []
                // Fail any pending VFS directory listings cleanly on disconnect.
                for (_, cont) in s.pendingVfsListRequests {
                    cont.resume(returning: nil)
                }
                s.pendingVfsListRequests.removeAll()
                s.wirelessVfs.updateConnectedDevice(deviceId: nil, deviceName: nil, connected: false)
                // [OPT-5] Halt pasteboard polling immediately when disconnected.
                s.clipboardV2.isConnected = false
                s.clipboardV2.stopMonitoring()
                s.clipboardManager.isConnected = false
                // [FEAT-12] Notify Eco Power Engine peer is unreachable.
                s.ecoPower.updatePeerReachable(false)
                s.diagnosticsHealth.updateLiveTelemetry(transportMode: "disconnected", rttMs: nil)
                s.diagnosticsHealth.recordEvent("Disconnected from peer")
                s.parallelChunkedTransfer.onNetworkDropped()
                s.reverseAudioStreamer.stopStreaming(notifyPeer: false)
                s.universalControl.releaseCapture(reason: "disconnect", notifyPeer: false)
                s.sidecarDisplay.stopSession(notifyPeer: false)
                s.macRemoteDesktop.handlePeerDisconnected()
                s.liveDictation.onDisconnected()
                s.bandwidthQos.clearAllAutomaticSignals()
                // [OPT-4] Exit connected standby and trigger a bounded 15s burst discovery.
                s.discovery.setConnectedStandby(false)
                if !s.trustResetRequired {
                    s.discovery.triggerBurstDiscovery(reason: "disconnect")
                }
                s.updateShareExtensionSnapshot()
                // [OPT-2] Schedule event-driven one-shot backoff reconnect only while disconnected.
                if shouldProbe {
                    s.scheduleEventDrivenReconnectProbeIfNeeded(immediate: false)
                }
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
        cb.onTrustResetRequired = { message in
            MainActor.assumeIsolated {
                let s = AppState.shared
                s.trustResetRequired = true
                s.continuityStatusError = message
                s.continuityPhase = .disconnected
                s.trustedDevices = s.keychain.loadTrustedDevices()
                s.cancelReconnectTimer()
            }
        }
        cb.onLatencyMs = { rtt in
            MainActor.assumeIsolated {
                let s = AppState.shared
                s.continuityLatencyMs = rtt
                s.diagnosticsHealth.updateLiveTelemetry(
                    transportMode: s.transportBadgeText,
                    rttMs: Double(rtt)
                )
            }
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
                    _ = s.contextAutomation.ingestPhoneBattery(
                        levelPercent: payload.percent,
                        isCharging: payload.isCharging,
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
                let handledByV2 = s.notificationSyncV2.activeNotifications.contains { $0.payload.key == item.notifKey }
                if s.notificationSyncEnabled && !handledByV2 {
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
                let s = AppState.shared
                s.transferEngine.handleInboundOffer(offer, autoAcceptTrusted: s.autoAcceptTrustedTransfers)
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
                let s = AppState.shared
                guard let url = Validation.safeWebURL(shared.url) else { return }
                s.currentLocalActivity = ShareExtensionIPC.publishLocalWebActivity(url: url, title: shared.title)
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(url.absoluteString, forType: .string)
                if s.autoOpenReceivedLinks {
                    NSWorkspace.shared.open(url)
                }
            }
        }
        cb.onTextShare = { shared in
            MainActor.assumeIsolated {
                guard !shared.text.isEmpty, shared.text.utf8.count <= 512 * 1024 else { return }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(shared.text, forType: .string)
            }
        }
        cb.onCapabilitiesNegotiated = { negotiated in
            MainActor.assumeIsolated {
                let s = AppState.shared
                s.negotiatedProtocolVersion = negotiated.protocolVersion
                s.negotiatedCapabilities = negotiated.capabilities
                if s.continuityConnected {
                    if negotiated.isV2 {
                        s.clipboardManager.isConnected = false
                        s.clipboardV2.autoSyncEnabled = s.clipboardSyncEnabled
                        s.clipboardV2.isConnected = true
                        s.clipboardV2.startMonitoring()
                    } else {
                        s.clipboardV2.isConnected = false
                        s.clipboardV2.stopMonitoring()
                        s.clipboardManager.isConnected = true
                    }
                }
            }
        }
        cb.onV2Envelope = { rawData in
            Task { @MainActor in
                let s = AppState.shared
                let envelope: RawWireEnvelope
                do {
                    envelope = try ProtocolCodec.decoder.decode(RawWireEnvelope.self, from: rawData)
                } catch {
                    NSLog("[DroidLink][V2Decode] Failed to decode RawWireEnvelope (%d bytes): %@", rawData.count, "\(error)")
                    return
                }
                if s.virtualAvBridge.handledTypes.contains(envelope.type) {
                    await s.virtualAvBridge.handle(envelope: envelope)
                }
                if s.zeroAdbMirror.handledTypes.contains(envelope.type) {
                    await s.zeroAdbMirror.handle(envelope: envelope)
                }
                if s.multiNetwork.handledTypes.contains(envelope.type) {
                    await s.multiNetwork.handle(envelope: envelope)
                }
                if s.continuityV3.handledTypes.contains(envelope.type) {
                    await s.continuityV3.handle(envelope: envelope)
                }
                if s.bleProximityEngine.handledTypes.contains(envelope.type) {
                    await s.bleProximityEngine.handle(envelope: envelope)
                }
                if s.parallelChunkedTransfer.handledTypes.contains(envelope.type) {
                    await s.parallelChunkedTransfer.handle(envelope: envelope)
                }
                if s.trackpadReceiver.handledTypes.contains(envelope.type) {
                    await s.trackpadReceiver.handle(envelope: envelope)
                }
                if s.reverseAudioStreamer.handledTypes.contains(envelope.type) {
                    await s.reverseAudioStreamer.handle(envelope: envelope)
                }
                if s.proximityAutoLockManager.handledTypes.contains(envelope.type) {
                    await s.proximityAutoLockManager.handle(envelope: envelope)
                }
                if s.notificationSyncV2.handledTypes.contains(envelope.type) {
                    await s.notificationSyncV2.handle(envelope: envelope)
                    if envelope.type == .notificationPost || envelope.type == .notificationUpdate,
                       let post = try? envelope.decodePayload(NotificationPostPayload.self),
                       s.notificationSyncV2.isPackageAllowed(post.packageName) {
                        let bridged = V1NotificationPostPayload(
                            notifKey: post.key,
                            packageName: post.packageName,
                            appName: post.appName,
                            title: post.title,
                            body: post.text,
                            timestampMs: post.timestamp,
                            canReply: post.canReply,
                            actions: post.actions.map(\.title),
                            category: post.category
                        )
                        s.mirroredNotifications.removeAll { $0.notifKey == bridged.notifKey }
                        s.mirroredNotifications.insert(bridged, at: 0)
                        if s.mirroredNotifications.count > 100 {
                            s.mirroredNotifications.removeLast(s.mirroredNotifications.count - 100)
                        }
                    } else if envelope.type == .notificationDismiss,
                              let dismiss = try? envelope.decodePayload(NotificationDismissPayload.self) {
                        s.mirroredNotifications.removeAll { $0.notifKey == dismiss.key }
                    }
                }
                if s.smsAndCallV2.handledTypes.contains(envelope.type) {
                    await s.smsAndCallV2.handle(envelope: envelope)
                }
                if s.systemSyncV2.handledTypes.contains(envelope.type) {
                    await s.systemSyncV2.handle(envelope: envelope)
                }
                if s.clipboardV2.handledTypes.contains(envelope.type) {
                    await s.clipboardV2.handle(envelope: envelope)
                }
                if s.findMyMac.handledTypes.contains(envelope.type) {
                    await s.findMyMac.handle(envelope: envelope)
                }
                if s.screenshotAutoPush.handledTypes.contains(envelope.type) {
                    await s.screenshotAutoPush.handle(envelope: envelope)
                }
                if s.quickNotes.handledTypes.contains(envelope.type) {
                    await s.quickNotes.handle(envelope: envelope)
                }
                if s.scheduledBackup.handledTypes.contains(envelope.type) {
                    await s.scheduledBackup.handle(envelope: envelope)
                }
                if s.ecoPower.handledTypes.contains(envelope.type) {
                    await s.ecoPower.handle(envelope: envelope)
                }
                if s.privacyShield.handledTypes.contains(envelope.type) {
                    await s.privacyShield.handle(envelope: envelope)
                }
                if s.diagnosticsHealth.handledTypes.contains(envelope.type) {
                    await s.diagnosticsHealth.handle(envelope: envelope)
                }
                if s.wirelessVfs.handledTypes.contains(envelope.type) {
                    await s.wirelessVfs.handle(envelope: envelope)
                }
                if s.fileSyncV2.handledTypes.contains(envelope.type) {
                    await s.fileSyncV2.handle(envelope: envelope)
                }
                if s.onDeviceOcr.handledTypes.contains(envelope.type) {
                    await s.onDeviceOcr.handle(envelope: envelope)
                }
                if s.universalControl.handledTypes.contains(envelope.type) {
                    await s.universalControl.handle(envelope: envelope)
                }
                if s.sidecarDisplay.handledTypes.contains(envelope.type) {
                    await s.sidecarDisplay.handle(envelope: envelope)
                }
                if s.macRemoteDesktop.handledTypes.contains(envelope.type) {
                    await s.macRemoteDesktop.handle(envelope: envelope)
                }
                if s.instantHotspot.handledTypes.contains(envelope.type) {
                    await s.instantHotspot.handle(envelope: envelope)
                }
                if s.continuityScanner.handledTypes.contains(envelope.type) {
                    await s.continuityScanner.handle(envelope: envelope)
                }
                if s.callAudioHelper.handledTypes.contains(envelope.type) {
                    await s.callAudioHelper.handle(envelope: envelope)
                }
                if s.contextAutomation.handledTypes.contains(envelope.type) {
                    await s.contextAutomation.handle(envelope: envelope)
                }
                if s.webcamLiveControl.handledTypes.contains(envelope.type) {
                    await s.webcamLiveControl.handle(envelope: envelope)
                }
                if s.liveDictation.handledTypes.contains(envelope.type) {
                    await s.liveDictation.handle(envelope: envelope)
                }
                if s.biometricAuthServer.handledTypes.contains(envelope.type) {
                    await s.biometricAuthServer.handle(envelope: envelope)
                }
                if s.localIpcBridge.handledTypes.contains(envelope.type) {
                    await s.localIpcBridge.handle(envelope: envelope)
                }
                if s.mediaAndRemote.handledTypes.contains(envelope.type) {
                    await s.mediaAndRemote.handle(envelope: envelope)
                }
                if s.findMyPhone.handledTypes.contains(envelope.type) {
                    await s.findMyPhone.handle(envelope: envelope)
                }
                if s.macroDeck.handledTypes.contains(envelope.type) {
                    await s.macroDeck.handle(envelope: envelope)
                }
                if envelope.type == .fsListResponse,
                   let vfsResp = try? envelope.decodePayload(FsListResponsePayload.self),
                   let cont = s.pendingVfsListRequests.removeValue(forKey: vfsResp.requestId) {
                    cont.resume(returning: FolderListing.from(vfsResponse: vfsResp))
                }
            }
        }
        sessionManager.callbacks = cb
    }

    func activeChipkaoPayloadSummary() -> String {
        let pb = NSPasteboard.general
        if let fileURLs = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           let first = fileURLs.first {
            return fileURLs.count == 1 ? first.lastPathComponent : "\(fileURLs.count) copied files"
        }
        if let str = pb.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines), !str.isEmpty {
            return String(str.prefix(40))
        }
        if let latestShot = Self.locateLatestMacScreenshotOrImage() {
            return latestShot.lastPathComponent
        }
        return "Active Mac Clipboard"
    }

    func executeChipkaoWifiHandoff() {
        let pb = NSPasteboard.general
        if let fileURLs = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !fileURLs.isEmpty {
            sendFilesViaContinuity(fileURLs)
            return
        }
        if let str = pb.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines), !str.isEmpty {
            sendClipboardOneTap()
            return
        }
        sendLatestScreenshotOneTap()
    }

    private func syncDiscoveryPresence() {
        let shortFp = String(((try? keychain.ensureIdentity().fingerprint) ?? "").prefix(16))
        discovery.updateLocalPresence(controlPort: continuityPort, transferPort: transferEngine.port, shortFingerprint: shortFp)
    }

    // MARK: Compact QR Pairing, Zero-QR Nearby Pairing & Clean Re-Pairing

    func refreshPairingQR() {
        let lanIPs = MacNetwork.localLANIPv4Addresses()
        let ip = lanIPs.first ?? "192.168.1.2"
        localMacLANIP = ip
        do {
            let identity = try keychain.ensureIdentity()
            let token = sessionManager.rotateQRToken()
            droidLinkPairingPIN = sessionManager.currentPairingPIN
            // [FIX-2] Prefer canonical `dl2://` compact QR URI carrying full 64-hex SHA-256 fingerprint.
            if let compactDl2 = try? sessionManager.buildCompactQRURI(hosts: lanIPs.isEmpty ? [ip] : lanIPs) {
                droidLinkPairingURI = compactDl2
            } else {
                let shortId = String(keychain.localDeviceId.prefix(8))
                let compactName = String(QuickShareReceiver.macName().prefix(18))
                let shortFp = String(identity.fingerprint.prefix(16))
                let uri = DroidLinkPairingURI(
                    deviceId: shortId,
                    deviceName: compactName,
                    ip: ip,
                    controlPort: continuityPort,
                    transferPort: transferEngine.port,
                    certFingerprint: shortFp,
                    token: token
                )
                droidLinkPairingURI = uri.uriString
            }
            continuityStatusError = nil
            syncDiscoveryPresence()
            discovery.triggerBurstDiscovery(reason: "pairing_refresh")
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
        trustResetRequired = false
        continuityStatusError = nil
        let existing = keychain.trustedDevice(byId: peer.deviceId)
        let certMatches = existing != nil && (peer.shortFingerprint.isEmpty ||
            existing!.certFingerprint.uppercased().hasPrefix(peer.shortFingerprint.uppercased()))
        sessionManager.connectToBonjourEndpoint(peer, initiatePairing: !certMatches, userInitiated: true)
    }

    func connectOrTogglePrimaryDevice() {
        if continuityConnected {
            disconnectContinuity()
            return
        }
        trustResetRequired = false
        reconnectBackoffSteps = 0
        nextReconnectProbeAt = .distantPast
        discovery.broadcastPresenceNow()
        if tryAutoConnectDiscoveredTrustedPeer(userInitiated: true) { return }
        if let firstTrusted = trustedDevices.first,
           let ip = firstTrusted.lastKnownIP,
           Validation.isDirectContinuityPeerIPv4(ip, lanOnlyStrict: privacyShield.lanOnlyStrictMode),
           privacyShield.isHostAllowed(ip) {
            continuityPhase = .handshaking
            sessionManager.connectToPeer(host: ip, port: firstTrusted.controlPort, initiatePairing: false, userInitiated: true)
            return
        }
        if let firstNearby = discoveredPeers.first {
            pairWithDiscoveredPeer(firstNearby)
            return
        }
        showPairing()
    }

    func disconnectContinuity() {
        sessionManager.disconnectActive()
    }

    func revokeTrustedDevice(_ device: TrustedAndroidDevice) {
        sessionManager.revokeAndDisconnect(deviceId: device.deviceId)
        trustStore.unpair(deviceId: device.deviceId)
        privacyShield.recordSessionRevocation(deviceId: device.deviceId, reason: "User revoked trust")
        trustedDevices = keychain.loadTrustedDevices()
    }

    /// Cleanly wipes all pinned trust state, closes stale sockets, rotates tokens, and restarts listeners.
    func resetAndRePairAll() {
        if let active = activeContinuityDevice {
            sessionManager.revokeAndDisconnect(deviceId: active.deviceId)
            privacyShield.recordSessionRevocation(deviceId: active.deviceId, reason: "Reset all trusted devices")
        }
        sessionManager.resetAllTrustAndRestart()
        trustedDevices = []
        trustResetRequired = false
        continuityStatusError = nil
        reconnectBackoffSteps = 0
        nextReconnectProbeAt = .distantPast
        cancelReconnectTimer()
        refreshPairingQR()
        discovery.triggerBurstDiscovery(reason: "trust_reset")
        flashHandoffFeedback("Trust reset — ready to pair")
    }

    // MARK: Event-Driven USB Direct + NWPathMonitor Reconnect (Zero 2s Polling, [OPT-2])

    func cancelReconnectTimer() {
        reconnectTimer?.invalidate()
        reconnectTimer = nil
    }

    func handleUsbTopologyChanged(attached: Bool) async {
        diagnosticsHealth.recordEvent("IOKit USB topology changed (attached=\(attached))")
        if attached {
            // Immediate Wired USB Direct Mode attempt on `:47931` (`DroidLinkPorts.usbWsPort`).
            if !trustedDevices.isEmpty, continuityTransport != .usb {
                sessionManager.connectToUsbDirect()
            }
        }
        // Optional ADB forward sync only when user has ADB installed and USB topology actually changed.
        if let adb {
            devices = await adb.devices()
            await syncUSBContinuityTunnelIfNeeded()
        }
    }

    func handleNetworkPathChanged(_ snapshot: MacNetworkPathMonitor.Snapshot) {
        macRouterIP = MacNetwork.wifiRouterIP()
        instantHotspot.updateWifiReachability(hasActiveWifi: snapshot.isSatisfied)
        if let primary = snapshot.localIPv4s.first {
            localMacLANIP = primary
        }
        multiNetwork.refreshLocalInterfaces(publishToPeer: continuityConnected)
        refreshPairingQR()
        guard snapshot.isSatisfied, !continuityConnected else { return }
        reconnectBackoffSteps = 0
        nextReconnectProbeAt = .distantPast
        discovery.triggerBurstDiscovery(reason: "network_change")
        scheduleEventDrivenReconnectProbeIfNeeded(immediate: true)
    }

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
                    // Reverse-tunnel Android-initiated mTLS streams (Zero-ADB Mirror :47925, Virtual Webcam :47924)
                    // so `127.0.0.1` works seamlessly over USB with zero Wi-Fi dependency.
                    _ = await adb.reverse(
                        remotePort: Int(DroidLinkPorts.mirrorStreamPort),
                        localPort: Int(DroidLinkPorts.mirrorStreamPort),
                        serial: usb.serial
                    )
                    _ = await adb.reverse(
                        remotePort: Int(DroidLinkPorts.virtualWebcamPort),
                        localPort: Int(DroidLinkPorts.virtualWebcamPort),
                        serial: usb.serial
                    )
                }
            }
            if !trustedDevices.isEmpty, continuityTransport != .usb {
                sessionManager.connectToUsbDirect()
            }
        } else if let stale = forwardedUSBSerial {
            forwardedUSBSerial = nil
            await adb.removeForward(localPort: DroidLinkProtocol.usbForwardedControlPort, serial: stale)
            await adb.removeForward(localPort: DroidLinkProtocol.usbForwardedTransferPort, serial: stale)
            await adb.removeReverse(remotePort: Int(DroidLinkPorts.mirrorStreamPort), serial: stale)
            await adb.removeReverse(remotePort: Int(DroidLinkPorts.virtualWebcamPort), serial: stale)
        }
    }

    /// Event-driven one-shot exponential backoff reconnect (`2s -> 4s -> 8s -> 16s -> 30s`).
    /// Never runs while connected so macOS App Nap activates cleanly (`[OPT-2]`).
    func scheduleEventDrivenReconnectProbeIfNeeded(immediate: Bool) {
        cancelReconnectTimer()
        guard autoReconnectEnabled, !continuityConnected, !trustResetRequired else { return }
        trustedDevices = keychain.loadTrustedDevices()
        guard !trustedDevices.isEmpty else {
            if continuityPhase != .handshaking { continuityPhase = .disconnected }
            return
        }

        if immediate {
            executeSingleReconnectProbe()
            return
        }

        let intervals: [TimeInterval] = [2.0, 4.0, 8.0, 16.0, 30.0]
        let delay = intervals[min(reconnectBackoffSteps, intervals.count - 1)]
        reconnectBackoffSteps = min(reconnectBackoffSteps + 1, intervals.count - 1)
        nextReconnectProbeAt = Date().addingTimeInterval(delay)

        let timer = Timer(timeInterval: delay, repeats: false) { _ in
            Task { @MainActor in
                AppState.shared.executeSingleReconnectProbe()
            }
        }
        timer.tolerance = min(5.0, delay * 0.25)
        RunLoop.main.add(timer, forMode: .common)
        reconnectTimer = timer
    }

    private func executeSingleReconnectProbe() {
        cancelReconnectTimer()
        guard autoReconnectEnabled, !continuityConnected, !trustResetRequired else { return }
        trustedDevices = keychain.loadTrustedDevices()
        guard !trustedDevices.isEmpty else {
            if continuityPhase != .handshaking { continuityPhase = .disconnected }
            return
        }

        if continuityPhase == .disconnected {
            continuityPhase = .probing
        }

        // 1. Always probe Wired USB Direct (`127.0.0.1:47931` / `adb forward`) alongside LAN/Bonjour
        //    so a stale USB tunnel or stale Bonjour record never blocks fallback to cached Wi-Fi IPs.
        if forwardedUSBSerial != nil || hasUSBDevice {
            sessionManager.connectToUsbDirect()
        } else if adb != nil {
            Task { @MainActor [weak self] in
                await self?.syncUSBContinuityTunnelIfNeeded()
            }
        }

        // 2. Probe Bonjour / UDP discovered trusted peers
        _ = tryAutoConnectDiscoveredTrustedPeer(userInitiated: false)

        // 3. Probe cached private LAN / Mesh VPN IP + Hotspot router (honoring LAN-Only Strict Mode)
        var probedHosts = Set<String>()
        let lanOnlyStrict = privacyShield.lanOnlyStrictMode
        for trusted in trustedDevices {
            if let ip = trusted.lastKnownIP,
               Validation.isDirectContinuityPeerIPv4(ip, lanOnlyStrict: lanOnlyStrict),
               privacyShield.isHostAllowed(ip),
               !probedHosts.contains(ip) {
                probedHosts.insert(ip)
                sessionManager.connectToPeer(host: ip, port: trusted.controlPort, initiatePairing: false, userInitiated: false)
            }
        }
        if let router = macRouterIP,
           lastWasHotspot,
           Validation.isPrivateLANIPv4(router),
           privacyShield.isHostAllowed(router),
           !probedHosts.contains(router) {
            sessionManager.connectToPeer(host: router, port: Int(DroidLinkProtocol.defaultControlPort), initiatePairing: false, userInitiated: false)
        }

        // Schedule next one-shot probe with exponential backoff (cancelled immediately on connect).
        scheduleEventDrivenReconnectProbeIfNeeded(immediate: false)
    }

    @discardableResult
    func tryAutoConnectDiscoveredTrustedPeer(userInitiated: Bool = false) -> Bool {
        guard (autoReconnectEnabled || userInitiated), !continuityConnected else { return false }
        for peer in discoveredPeers {
            if let trusted = trustedDevices.first(where: { $0.deviceId == peer.deviceId }) {
                let certMatches = peer.shortFingerprint.isEmpty ||
                    trusted.certFingerprint.uppercased().hasPrefix(peer.shortFingerprint.uppercased())
                if certMatches || userInitiated {
                    sessionManager.connectToBonjourEndpoint(peer, initiatePairing: !certMatches, userInitiated: userInitiated)
                    return true
                }
            }
        }
        return false
    }

    // MARK: AirDrop Actions: Files, Folders, Clipboard, Latest Screenshot, URLs, Text

    func chooseAndSendFilesOrFolders() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "AirDrop to Android"
        panel.message = "Choose files or entire folders to stream over encrypted TLS."
        if panel.runModal() == .OK {
            sendFilesViaContinuity(panel.urls)
        }
    }

    func sendFilesViaContinuity(_ urls: [URL]) {
        let valid = urls.filter(\.isFileURL)
        guard !valid.isEmpty else { return }

        if continuityConnected, let peer = activeContinuityDevice {
            let usbAvailable = continuityTransport == .usb && forwardedUSBSerial != nil
            let baseLanCandidates = [continuityPeerHost, peer.lastKnownIP ?? ""]
                .filter { !$0.isEmpty && $0 != "127.0.0.1" }
            let lanCandidates = multiNetwork.rankedPeerHosts(fallbackHosts: baseLanCandidates)
            let host = usbAvailable ? "127.0.0.1" : (lanCandidates.first ?? continuityPeerHost)
            let port = usbAvailable ? DroidLinkProtocol.usbForwardedTransferPort : peer.transferPort

            let apkFiles = valid.filter { $0.pathExtension.lowercased() == "apk" }
            let nonApkFiles = valid.filter { $0.pathExtension.lowercased() != "apk" }

            // [FEAT-14] Zero-ADB Wireless .apk Drag-and-Drop Installer: stream over SHA-256 mTLS + send apk_install_request
            for apkURL in apkFiles {
                let transferId = parallelChunkedTransfer.sendFile(
                    url: apkURL,
                    peerDeviceId: peer.deviceId,
                    peerName: peer.name,
                    peerHost: host,
                    fallbackHosts: lanCandidates
                )
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if let req = await self.fileSyncV2.buildApkInstallRequest(fileURL: apkURL, transferId: transferId) {
                        await self.fileSyncV2.sendApkInstallRequest(req, toDeviceId: peer.deviceId)
                    }
                }
            }

            let supportsChunked = sessionManager.negotiatedCapabilities.supports(
                DroidLinkProtocol.Capability.chunkedTransferParallel
            )
            if !nonApkFiles.isEmpty {
                if supportsChunked {
                    var largeFiles: [URL] = []
                    var standardItems: [URL] = []
                    for url in nonApkFiles {
                        let vals = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                        if vals?.isRegularFile == true, Int64(vals?.fileSize ?? 0) > ChunkTransferPlanner.chunkedThresholdBytes {
                            largeFiles.append(url)
                        } else {
                            standardItems.append(url)
                        }
                    }
                    for largeFile in largeFiles {
                        _ = parallelChunkedTransfer.sendFile(
                            url: largeFile,
                            peerDeviceId: peer.deviceId,
                            peerName: peer.name,
                            peerHost: host,
                            fallbackHosts: lanCandidates
                        )
                    }
                    if !standardItems.isEmpty {
                        transferEngine.startOutbound(urls: standardItems, peerName: peer.name, peerHost: lanCandidates.first ?? host, peerTransferPort: port)
                    }
                } else {
                    transferEngine.startOutbound(urls: nonApkFiles, peerName: peer.name, peerHost: lanCandidates.first ?? host, peerTransferPort: port)
                }
            }
            if !apkFiles.isEmpty && nonApkFiles.isEmpty {
                flashHandoffFeedback("Installing \(apkFiles.count == 1 ? apkFiles[0].lastPathComponent : "\(apkFiles.count) .apk packages") (Zero-ADB)…")
            } else {
                flashHandoffFeedback("Sending \(valid.count == 1 ? valid[0].lastPathComponent : "\(valid.count) items")…")
            }
            return
        }

        // Fallback to ADB push into /sdcard/Download if USB/Wireless ADB is ready!
        if let adb, let phone = pickDevice(from: devices) {
            FileBrowser.shared.transfers.send(valid, into: .downloads, using: adb, serial: phone.serial)
            flashHandoffFeedback("Sending via ADB to Downloads…")
            return
        }

        // [FEAT-19] Queue regular files into the persistent Offline Queue when paired & disconnected!
        if let primaryTrusted = trustedDevices.first {
            var queuedCount = 0
            for url in valid {
                if (try? offlineQueue.enqueueFile(url: url, peerDeviceId: primaryTrusted.deviceId)) != nil {
                    queuedCount += 1
                }
            }
            if queuedCount > 0 {
                flashHandoffFeedback("Queued \(queuedCount) item\(queuedCount == 1 ? "" : "s") for delivery on reconnect")
                return
            }
        }

        show(.phoneNotFound())
    }

    /// 1-Tap Instant Clipboard Handoff (handles copied Finder files, web URLs, text, and PNG/TIFF images).
    func sendClipboardOneTap() {
        let pb = NSPasteboard.general
        if let fileURLs = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !fileURLs.isEmpty {
            sendFilesViaContinuity(fileURLs)
            return
        }
        guard continuityConnected else {
            flashHandoffFeedback("Connect to Android first")
            return
        }
        let useV2 = sessionManager.negotiatedCapabilities.isV2 || negotiatedProtocolVersion >= 2
        if let str = pb.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines), !str.isEmpty {
            if Validation.safeWebURL(str) != nil {
                sendURLToAndroid(str)
                flashHandoffFeedback("Link sent to Android")
            } else {
                if useV2 {
                    _ = clipboardV2.pushCurrentClipboardNow(
                        includeImages: clipboardImageSyncEnabled,
                        toDeviceId: activeContinuityDevice?.deviceId
                    )
                } else {
                    clipboardManager.pushCurrentClipboardNow()
                }
                flashHandoffFeedback("Clipboard synced to Android")
            }
            return
        }
        if useV2 {
            _ = clipboardV2.pushCurrentClipboardNow(
                includeImages: clipboardImageSyncEnabled,
                toDeviceId: activeContinuityDevice?.deviceId
            )
        } else {
            clipboardManager.pushCurrentClipboardNow()
        }
        flashHandoffFeedback("Clipboard image synced")
    }

    /// 1-Tap "Send Latest Screenshot / Photo" from macOS screenshot directory, Desktop, or Downloads.
    func sendLatestScreenshotOneTap() {
        if let latest = Self.locateLatestMacScreenshotOrImage() {
            sendFilesViaContinuity([latest])
        } else {
            flashHandoffFeedback("No recent screenshot found — choose a file")
            chooseAndSendFilesOrFolders()
        }
    }

    static func locateLatestMacScreenshotOrImage() -> URL? {
        let fm = FileManager.default
        var candidateDirs: [URL] = []

        if let customPath = UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "location") {
            let expanded = (customPath as NSString).expandingTildeInPath
            let url = URL(fileURLWithPath: expanded, isDirectory: true)
            if fm.fileExists(atPath: url.path) { candidateDirs.append(url) }
        }
        if let desktop = fm.urls(for: .desktopDirectory, in: .userDomainMask).first {
            candidateDirs.append(desktop)
        }
        if let pictures = fm.urls(for: .picturesDirectory, in: .userDomainMask).first {
            candidateDirs.append(pictures)
        }
        if let downloads = fm.urls(for: .downloadsDirectory, in: .userDomainMask).first {
            candidateDirs.append(downloads)
        }

        let imageExts: Set<String> = ["png", "jpg", "jpeg", "heic", "webp"]
        var newestScreenshot: (url: URL, date: Date)?
        var newestImage: (url: URL, date: Date)?

        for dir in candidateDirs {
            guard let items = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ) else { continue }

            for item in items {
                let ext = item.pathExtension.lowercased()
                guard imageExts.contains(ext),
                      let vals = try? item.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey]),
                      vals.isRegularFile == true,
                      let modDate = vals.contentModificationDate else { continue }

                let lowerName = item.lastPathComponent.lowercased()
                if lowerName.contains("screen") || lowerName.contains("droidlink") || lowerName.contains("clean") {
                    if newestScreenshot == nil || modDate > newestScreenshot!.date {
                        newestScreenshot = (item, modDate)
                    }
                }
                if newestImage == nil || modDate > newestImage!.date {
                    newestImage = (item, modDate)
                }
            }
        }
        return newestScreenshot?.url ?? newestImage?.url
    }

    func flashHandoffFeedback(_ text: String) {
        handoffFeedbackMessage = text
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            if self.handoffFeedbackMessage == text {
                self.handoffFeedbackMessage = nil
            }
        }
    }

    func acceptInboundTransfer(_ job: ContinuityTransferJob) {
        transferEngine.acceptInboundSession(job.id)
    }

    func declineInboundTransfer(_ job: ContinuityTransferJob) {
        transferEngine.declineInboundSession(job.id)
    }

    func retryTransferJob(_ job: ContinuityTransferJob) {
        guard job.canRetry else { return }
        sendFilesViaContinuity(job.sourceURLs)
    }

    func cancelTransferJob(_ job: ContinuityTransferJob) {
        transferEngine.cancelSession(job.id)
    }

    func sendURLToAndroid(_ rawURL: String, title: String? = nil) {
        guard let safe = Validation.safeWebURL(rawURL) else { return }
        if continuityConnected {
            _ = continuityV3.sendBrowserTabHandoff(
                url: safe.absoluteString,
                title: title,
                openImmediately: true,
                toDeviceId: activeContinuityDevice?.deviceId
            )
            return
        }
        // [FEAT-19] Persist browser URL into offline queue when disconnected with a paired phone.
        if let peerId = trustedDevices.first?.deviceId {
            _ = try? offlineQueue.enqueueBrowserLink(
                url: safe.absoluteString,
                title: title ?? safe.host ?? "Web Link",
                peerDeviceId: peerId
            )
            flashHandoffFeedback("Queued link for delivery on reconnect")
        }
    }

    func sendTextToAndroid(_ text: String, title: String? = nil) {
        guard !text.isEmpty else { return }
        if continuityConnected {
            sessionManager.send(type: .textShare, payload: TextSharePayload(text: text, title: title))
            return
        }
        if let peerId = trustedDevices.first?.deviceId {
            _ = try? offlineQueue.enqueueClipboardText(text, peerDeviceId: peerId)
            flashHandoffFeedback("Queued text for delivery on reconnect")
        }
    }

    /// `[FIX-6]` Route inline notification replies over Protocol V2 (`NotificationSyncModule`).
    func replyToNotification(notifKey: String, text: String) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, continuityConnected else { return }
        notificationSyncV2.sendInlineReply(
            deviceId: activeContinuityDevice?.deviceId,
            notificationKey: notifKey,
            replyText: clean
        )
    }

    /// `[FIX-6]` Route notification dismissal over Protocol V2 (`NotificationSyncModule`).
    func dismissNotification(notifKey: String) {
        mirroredNotifications.removeAll { $0.notifKey == notifKey }
        notificationManager.removeAndroidNotification(notifKey: notifKey)
        guard continuityConnected else { return }
        notificationSyncV2.dismissNotification(
            deviceId: activeContinuityDevice?.deviceId,
            notificationKey: notifKey
        )
    }

    /// `[FIX-6]` Route call answer/decline controls over Protocol V2 (`SmsAndCallModule`).
    func performCallAction(callId: String, action: CallActionPayload.Action) {
        guard continuityConnected else { return }
        let command: CallControlCommand = (action == .answer) ? .answer : .decline(rejectSms: nil)
        smsAndCallV2.performCallControl(
            deviceId: activeContinuityDevice?.deviceId,
            callId: callId,
            command: command
        )
        if action == .reject, activeCall?.callId == callId {
            activeCall = nil
        }
    }

    /// `[FIX-6]` Route SMS replies over Protocol V2 (`SmsAndCallModule`) with dual-SIM `simSlot` support.
    func sendSmsReply(_ reply: SmsReplyPayload, simSlot: Int? = nil) {
        let clean = reply.body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, continuityConnected else { return }
        smsAndCallV2.sendSms(
            deviceId: activeContinuityDevice?.deviceId,
            address: reply.recipientNumber,
            body: clean,
            simSlot: simSlot ?? smsAndCallV2.selectedSimSlot
        )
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
            list.append(.init(id: dev.deviceId, name: dev.name, transport: transportBadgeText))
        } else if let adbDev = pickDevice(from: devices) {
            list.append(.init(id: adbDev.serial, name: adbDev.displayName, transport: adbDev.connection.rawValue))
        }
        // [FEAT-2] Include nearby Google Quick Share Android devices (no DroidLink required on Android!)
        for qsDev in quickShareSender.nearbyDevices {
            list.append(.init(
                id: QuickShareSender.shareExtensionIdPrefix + qsDev.id,
                name: qsDev.displayName,
                transport: "Quick Share (\(qsDev.kindLabel))"
            ))
        }
        ShareExtensionIPC.publishConnectedDevices(list)
    }

    func processQueuedShareExtensionJobs() {
        let jobs = ShareExtensionIPC.drainQueuedJobs()
        guard !jobs.isEmpty else { return }
        for job in jobs {
            if let targetId = job.targetDeviceId,
               let qsDevice = quickShareSender.deviceForShareExtensionId(targetId),
               !job.filePaths.isEmpty {
                let urls = job.filePaths.map { URL(fileURLWithPath: $0) }
                quickShareSender.sendFiles(urls, to: qsDevice)
                flashHandoffFeedback("Quick Sharing \(urls.count) item(s) to \(qsDevice.displayName)…")
                continue
            }
            guard continuityConnected || pickDevice(from: devices) != nil || !trustedDevices.isEmpty else { continue }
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

/// Bridges `DroidLinkFeatureModule` v2 typed envelopes onto the active mutual-TLS `DroidLinkSessionManager`.
final class SessionV2TransportRouter: DroidLinkTransportRouter, @unchecked Sendable {
    let localDeviceId: String
    private weak var sessionManager: DroidLinkSessionManager?

    init(localDeviceId: String, sessionManager: DroidLinkSessionManager) {
        self.localDeviceId = localDeviceId
        self.sessionManager = sessionManager
    }

    func send<P: Codable & Sendable>(
        type: MessageType,
        payload: P,
        toDeviceId targetDeviceId: String?
    ) async throws {
        guard let sessionManager else {
            let msg = "Control-plane session manager is unavailable"
            NSLog("[DroidLink][Transport] Cannot send %@: %@", type.rawValue, msg)
            throw NSError(
                domain: "DroidLink.Transport",
                code: 500,
                userInfo: [NSLocalizedDescriptionKey: msg]
            )
        }
        let data = try ProtocolCodec.encode(
            type: type,
            deviceId: localDeviceId,
            targetDeviceId: targetDeviceId,
            payload: payload
        )
        switch sessionManager.sendRawDataChecked(data) {
        case .success:
            return
        case .failure(let error):
            throw error
        }
    }
}

// MARK: - Native Floating macOS AirDrop Incoming Banner (`NSPanel` under Menu Bar)

@MainActor
final class AirDropBannerModel: ObservableObject {
    @Published var job: ContinuityTransferJob
    init(job: ContinuityTransferJob) { self.job = job }
}

@MainActor
final class AirDropBannerManager {
    static let shared = AirDropBannerManager()

    private var activeBanners: [String: (model: AirDropBannerModel, panel: NSPanel)] = [:]

    func presentOrUpdate(_ job: ContinuityTransferJob) {
        if case .cancelled = job.status {
            dismiss(job.id)
            return
        }
        if let existing = activeBanners[job.id] {
            existing.model.job = job
            resizeAndArrange(job.id)
            if case .completed = job.status {
                NSSound(named: "Glass")?.play()
                DispatchQueue.main.asyncAfter(deadline: .now() + 18) { [weak self] in
                    self?.dismiss(job.id)
                }
            }
            return
        }

        let model = AirDropBannerModel(job: job)
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 380, height: 150),
            styleMask: [.nonactivatingPanel, .fullSizeContentView, .borderless],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let root = AirDropFloatingCardView(
            model: model,
            onDismiss: { [weak self] in self?.dismiss(job.id) }
        )
        .environmentObject(AppState.shared)

        let host = NSHostingView(rootView: root)
        panel.contentView = host
        panel.setContentSize(host.fittingSize)
        activeBanners[job.id] = (model, panel)
        arrangePanels()
        panel.orderFrontRegardless()
    }

    func dismiss(_ sessionId: String) {
        guard let (_, panel) = activeBanners.removeValue(forKey: sessionId) else { return }
        panel.close()
        arrangePanels()
    }

    private func resizeAndArrange(_ sessionId: String) {
        guard let panel = activeBanners[sessionId]?.panel, let host = panel.contentView else { return }
        host.layoutSubtreeIfNeeded()
        panel.setContentSize(host.fittingSize)
        arrangePanels()
    }

    private func arrangePanels() {
        guard let screen = NSScreen.main?.visibleFrame else { return }
        var top = screen.maxY - 14
        for (_, entry) in activeBanners {
            let size = entry.panel.frame.size
            entry.panel.setFrameOrigin(NSPoint(x: screen.maxX - size.width - 14, y: top - size.height))
            top -= size.height + 10
        }
    }
}

struct AirDropFloatingCardView: View {
    @ObservedObject var model: AirDropBannerModel
    @EnvironmentObject private var state: AppState
    let onDismiss: () -> Void

    var body: some View {
        let job = model.job
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                AirDropThumbnailBadge(job: job, size: 44)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("AirDrop · \(job.peerName)")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button(action: onDismiss) {
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                    Text(job.summaryTitle)
                        .font(.system(size: 13.5, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text("\(job.fileNames.count) \(job.fileNames.count == 1 ? "item" : "items") · \(ByteCountFormatter.string(fromByteCount: job.totalBytes, countStyle: .file))")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
            }

            switch job.status {
            case .waitingApproval:
                Toggle("Auto-accept from trusted devices", isOn: $state.autoAcceptTrustedTransfers)
                    .font(.system(size: 11))
                    .toggleStyle(.checkbox)
                HStack(spacing: 8) {
                    Spacer()
                    Button("Decline") {
                        state.declineInboundTransfer(job)
                        onDismiss()
                    }
                    .controlSize(.small)
                    Button("Accept") {
                        state.acceptInboundTransfer(job)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }

            case .transferring:
                ProgressView(value: job.fraction)
                    .progressViewStyle(.linear)
                HStack {
                    Text(job.formattedSpeedAndETA.isEmpty ? "Receiving over TLS…" : job.formattedSpeedAndETA)
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Cancel") {
                        state.cancelTransferJob(job)
                    }
                    .controlSize(.mini)
                }

            case .completed(let urls):
                HStack {
                    Label("Saved to Downloads", systemImage: "checkmark.circle.fill")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Color(red: 0.06, green: 0.72, blue: 0.50))
                    Spacer()
                    if !urls.isEmpty {
                        Button("Show in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting(urls)
                            onDismiss()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }

            case .failed(let reason):
                Label(reason, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.orange)

            case .cancelled:
                EmptyView()
            }
        }
        .padding(14)
        .frame(width: 356)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
        )
    }
}

struct AirDropThumbnailBadge: View {
    let job: ContinuityTransferJob
    var size: CGFloat = 42

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.06))
                .frame(width: size, height: size)
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)
                )

            if let b64 = job.previewBase64List.first,
               let data = Data(base64Encoded: b64),
               let img = NSImage(data: data) {
                Image(nsImage: img)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size, height: size)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            } else {
                Image(systemName: Self.symbolForJob(job))
                    .font(.system(size: size * 0.46, weight: .medium))
                    .foregroundStyle(Color(red: 0.18, green: 0.45, blue: 0.92))
            }
        }
    }

    static func symbolForJob(_ job: ContinuityTransferJob) -> String {
        if job.containsFolders { return "folder.fill" }
        let mime = job.mimeTypes.first?.lowercased() ?? ""
        if mime.hasPrefix("image/") { return "photo.on.rectangle.angled" }
        if mime.hasPrefix("video/") { return "film" }
        if mime.hasPrefix("audio/") { return "waveform" }
        if mime.contains("pdf") { return "doc.richtext" }
        if mime.contains("zip") || mime.contains("tar") || mime.contains("gzip") { return "doc.zipper" }
        return "doc.on.doc"
    }
}

// MARK: - Local IPC & AppIntents Provider (`[FEAT-9]`)

extension AppState: LocalIpcServiceProvider {
    public func currentStatusSnapshot() -> LocalIpcStatusSnapshot {
        LocalIpcStatusSnapshot(
            version: Self.appVersion,
            connected: continuityConnected,
            peerName: activeContinuityPeerName,
            peerDeviceId: activeContinuityDevice?.deviceId,
            transport: transportBadgeText,
            mirrorActive: isMirroring || zeroAdbMirror.isStreaming || localIpcBridge.activeSingleAppMirror != nil,
            singleAppPackage: localIpcBridge.activeSingleAppMirror?.packageName
        )
    }

    public func searchContacts(query: String) -> [LocalIpcContactRecord] {
        let devId = activeContinuityDevice?.deviceId ?? ""
        let lowered = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var seen = Set<String>()
        var results: [LocalIpcContactRecord] = []

        for entry in smsAndCallV2.callHistoryByDevice[devId] ?? [] {
            guard seen.insert(entry.phoneNumber).inserted else { continue }
            let name = (entry.contactName?.isEmpty == false) ? entry.contactName! : entry.phoneNumber
            if lowered.isEmpty || name.lowercased().contains(lowered) || entry.phoneNumber.lowercased().contains(lowered) {
                results.append(LocalIpcContactRecord(name: name, phoneNumber: entry.phoneNumber))
            }
        }
        for thread in smsAndCallV2.threadsByDevice[devId] ?? [] {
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
        clipboardV2.history.prefix(max(1, limit)).compactMap { item in
            let preview = (item.text ?? "[Image/File]").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !preview.isEmpty else { return nil }
            return LocalIpcClipboardRecord(entryId: item.entryId, preview: preview, mimeType: item.mimeType)
        }
    }

    public func installedAndroidApps(query: String?) -> [LocalIpcAppRecord] {
        let devId = activeContinuityDevice?.deviceId ?? ""
        let lowered = query?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        return (notificationSyncV2.installedAppsByDevice[devId] ?? []).compactMap { app in
            if !lowered.isEmpty && !app.appName.lowercased().contains(lowered) && !app.packageName.lowercased().contains(lowered) {
                return nil
            }
            return LocalIpcAppRecord(packageName: app.packageName, appName: app.appName)
        }
    }

    public func placeCall(phoneNumber: String) -> Bool {
        smsAndCallV2.dial(deviceId: activeContinuityDevice?.deviceId, phoneNumber: phoneNumber, confirmed: true)
        return true
    }

    public func sendSms(phoneNumber: String, body: String) -> Bool {
        smsAndCallV2.sendSms(deviceId: activeContinuityDevice?.deviceId, address: phoneNumber, body: body)
        return true
    }

    public func sendLocalFile(url: URL) -> Bool {
        sendFilesViaContinuity([url])
        return true
    }

    public func launchMirror(appPackage: String?) -> Bool {
        let devId = activeContinuityDevice?.deviceId
        if let pkg = appPackage, !pkg.isEmpty {
            let launched = localIpcBridge.sendSingleAppMirrorLaunch(packageName: pkg, toDeviceId: devId)
            if launched {
                mirrorZeroAdb()
            }
            return launched
        }
        mirrorZeroAdb()
        return true
    }

    public func performQuickAction(_ action: LocalIpcQuickAction) -> String {
        let devId = activeContinuityDevice?.deviceId
        switch action {
        case .lockMac:
            MacScreenLockExecutor.lockScreenNow()
            return "Mac screen locked."
        case .ringPhone:
            Task {
                try? await v2TransportRouter.send(
                    type: .findPhoneRing,
                    payload: FindPhoneRingPayload(
                        durationSeconds: 60,
                        maxVolume: true,
                        flashTorch: true,
                        message: "Ring triggered from Mac via DroidLink"
                    ),
                    toDeviceId: devId
                )
            }
            return "Ringing paired Android phone."
        case .scanDocument:
            _ = continuityScanner.triggerDocumentScan(deviceId: devId)
            return "Document Scanner launched on Android."
        case .toggleBlackout:
            let next = !privacyShield.mirrorPrivacyBlackoutActive
            privacyShield.setMirrorPrivacyBlackout(enabled: next, blurLocally: true, deviceId: devId)
            return next ? "Mirroring Privacy Blackout enabled." : "Mirroring Privacy Blackout disabled."
        case .sendClipboard:
            sendClipboardOneTap()
            return "Pushed Mac clipboard to Android."
        case .toggleHotspot:
            instantHotspot.requestConnectToHotspot(deviceId: devId, peerName: activeContinuityPeerName)
            return "Instant Hotspot requested."
        case .refreshApps:
            notificationSyncV2.requestInstalledApps(fromDeviceId: devId, includeIcons: false)
            return "Refreshing installed Android app list."
        }
    }
}

