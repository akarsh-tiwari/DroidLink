// Built with DroidLink by Vaibhav Tripathi.

import DroidLinkCore
import Foundation
import Testing
@testable @preconcurrency import DroidLink

@Suite("Batch 9A macOS Wiring, Protocol V2 Interop & Web Companion Hotfixes")
struct Batch9MacOSWiringHotfixTests {

    // MARK: - 1. ProtocolV2 Cross-Platform Interop (Android <-> macOS)

    @Test("ProtocolV2 MessageType supports pair_revoke, proximity_handoff_cancel, chunked_transfer_resume, host_profile_update")
    func protocolV2NewMessageTypesRoundTrip() throws {
        let cases: [(MessageType, String)] = [
            (.pairRevoke, "pair_revoke"),
            (.proximityHandoffCancel, "proximity_handoff_cancel"),
            (.chunkedTransferResume, "chunked_transfer_resume"),
            (.hostProfileUpdate, "host_profile_update")
        ]

        for (msgType, expectedRaw) in cases {
            #expect(msgType.rawValue == expectedRaw)
            let encoded = try ProtocolCodec.encoder.encode(msgType)
            let decoded = try ProtocolCodec.decoder.decode(MessageType.self, from: encoded)
            #expect(decoded == msgType)
        }
    }

    @Test("ProximityHandoffConfirmPayload decodes Android transferId alias and optional reason/accepted")
    func proximityHandoffConfirmDecodesAndroidAlias() throws {
        let androidJson = """
        {
          "handoffId": "hf-001",
          "transferId": "xfer-android-99",
          "reason": "Accepted via BLE tap"
        }
        """
        let decoded = try ProtocolCodec.decoder.decode(
            ProximityHandoffConfirmPayload.self,
            from: Data(androidJson.utf8)
        )
        #expect(decoded.handoffId == "hf-001")
        #expect(decoded.accepted == true)
        #expect(decoded.transferSessionId == "xfer-android-99")
        #expect(decoded.reason == "Accepted via BLE tap")

        let macPayload = ProximityHandoffConfirmPayload(
            handoffId: "hf-002",
            accepted: false,
            transferSessionId: "xfer-mac-77",
            reason: "Declined"
        )
        let roundTripped = try ProtocolCodec.decoder.decode(
            ProximityHandoffConfirmPayload.self,
            from: try ProtocolCodec.encoder.encode(macPayload)
        )
        #expect(roundTripped == macPayload)
    }

    @Test("HostProfileSyncPayload decodes connectionPriority alias and defaults priority to 100")
    func hostProfileSyncDecodesConnectionPriorityAlias() throws {
        let androidJson = """
        {
          "deviceId": "mac-studio-1",
          "friendlyLabel": "Office Mac Studio",
          "mdnsHostname": "office-mac.local",
          "connectionPriority": 25
        }
        """
        let decoded = try ProtocolCodec.decoder.decode(
            HostProfileSyncPayload.self,
            from: Data(androidJson.utf8)
        )
        #expect(decoded.deviceId == "mac-studio-1")
        #expect(decoded.friendlyLabel == "Office Mac Studio")
        #expect(decoded.mdnsHostname == "office-mac.local")
        #expect(decoded.priority == 25)

        let minimalJson = """
        {
          "deviceId": "mac-air-2",
          "friendlyLabel": "Travel Air"
        }
        """
        let minimal = try ProtocolCodec.decoder.decode(
            HostProfileSyncPayload.self,
            from: Data(minimalJson.utf8)
        )
        #expect(minimal.priority == 100)

        let revokeDefault = try ProtocolCodec.decoder.decode(
            PairRevokePayload.self,
            from: Data("{}".utf8)
        )
        #expect(revokeDefault.reason == "Revoked by peer")

        let cancelPayload = try ProtocolCodec.decoder.decode(
            ProximityHandoffCancelPayload.self,
            from: Data(#"{"handoffId":"hf-cancel-1","reason":"Moved apart"}"#.utf8)
        )
        #expect(cancelPayload.handoffId == "hf-cancel-1")
        #expect(cancelPayload.reason == "Moved apart")
    }

    // MARK: - 2. PrivacyShieldManager Remote pair_revoke Handling

    @Test("PrivacyShieldManager handles pair_revoke envelope, invokes callback, and appends verified audit entry")
    @MainActor
    func privacyShieldHandlesRemotePairRevoke() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DroidLinkBatch9A-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let suiteName = "com.droidlink.tests.batch9a.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let shield = PrivacyShieldManager(
            router: nil,
            defaults: defaults,
            auditLogURL: tempDir.appendingPathComponent("audit.jsonl")
        )
        #expect(shield.handledTypes.contains(.pairRevoke))

        var capturedRevocation: (deviceId: String, reason: String)?
        shield.onRemoteSessionRevoked = { deviceId, reason in
            capturedRevocation = (deviceId, reason)
        }

        let wire = WireEnvelope(
            deviceId: "android-pixel-9-pro",
            type: .pairRevoke,
            payload: PairRevokePayload(reason: "Unpaired from Android settings")
        )
        let rawEnvelope = try ProtocolCodec.decoder.decode(
            RawWireEnvelope.self,
            from: try ProtocolCodec.encoder.encode(wire)
        )

        await shield.handle(envelope: rawEnvelope)

        #expect(capturedRevocation?.deviceId == "android-pixel-9-pro")
        #expect(capturedRevocation?.reason == "Unpaired from Android settings")
        #expect(shield.auditChainValid == true)
        #expect(shield.auditEntries.contains(where: {
            $0.category == "session_revocation" && $0.peerDeviceId == "android-pixel-9-pro"
        }))
    }

    // MARK: - 3. MultiNetworkTransportManager LAN-Only Strict Mode Enforcement

    @Test("MultiNetworkTransportManager blocks Tailscale/VPN & P2P STUN when LAN-Only Strict Mode is ON")
    @MainActor
    func multiNetworkRespectsLanOnlyStrictMode() async throws {
        let manager = MultiNetworkTransportManager(
            router: nil,
            lanOnlyStrictModeProvider: { true }
        )

        let payload = NetworkEndpointsPayload(
            endpoints: [
                NetworkEndpointDescriptor(
                    mode: ZeroDevTransportMode.wifiLanOrHotspot.rawValue,
                    host: "192.168.1.44",
                    port: Int(DroidLinkPorts.wsPort),
                    priority: ZeroDevTransportMode.wifiLanOrHotspot.priority,
                    interfaceName: "wlan0"
                ),
                NetworkEndpointDescriptor(
                    mode: ZeroDevTransportMode.meshVpn.rawValue,
                    host: "100.64.22.10",
                    port: Int(DroidLinkPorts.wsPort),
                    priority: ZeroDevTransportMode.meshVpn.priority,
                    interfaceName: "tun0"
                )
            ],
            activeMode: ZeroDevTransportMode.meshVpn.rawValue
        )
        let wire = WireEnvelope(
            deviceId: "android-peer-1",
            type: .networkEndpoints,
            payload: payload
        )
        let rawEnvelope = try ProtocolCodec.decoder.decode(
            RawWireEnvelope.self,
            from: try ProtocolCodec.encoder.encode(wire)
        )

        await manager.handle(envelope: rawEnvelope)

        let strictRanked = manager.rankedPeerHosts()
        #expect(strictRanked.contains("192.168.1.44"))
        #expect(!strictRanked.contains("100.64.22.10"))

        let relaxedRanked = manager.rankedPeerHosts(lanOnlyStrictMode: false)
        #expect(relaxedRanked.contains("192.168.1.44"))
        #expect(relaxedRanked.contains("100.64.22.10"))

        manager.probeStunAndSignalP2p()
        #expect(manager.stunReflexive == nil)
        #expect(manager.statusDetail.contains("LAN-Only Strict Mode"))
    }

    // MARK: - 4. GitHubAppUpdater Post-Exit Relaunch Guard

    @Test("GitHubAppUpdater builds deferred post-exit relaunch command without premature open -n")
    func updaterDeferredRelaunchWaitsForParentPidExit() {
        let args = GitHubAppUpdater.makeDeferredRelaunchArguments(
            pid: 54321,
            appPath: "/Applications/DroidLink.app"
        )
        #expect(args.count == 5)
        #expect(args[0] == "-c")
        #expect(args[1].contains("kill -0 \"$1\""))
        #expect(args[1].contains("/usr/bin/open \"$2\""))
        #expect(!args[1].contains("open -n"))
        #expect(args[2] == "--")
        #expect(args[3] == "54321")
        #expect(args[4] == "/Applications/DroidLink.app")
    }

    // MARK: - 5. LocalWebCompanionServer Guest Drop Session Controls

    @Test("LocalWebCompanionServer startGuestDropSession and revokeGuestDropSession manage 4-digit PIN lifecycle")
    @MainActor
    func webCompanionGuestDropHostControlsWork() {
        let guestManager = GuestDropSessionManager(ttlSeconds: 600)
        let server = LocalWebCompanionServer(
            macName: "Test MacBook Pro",
            guestDropManager: guestManager
        )

        #expect(server.guestDropStatus.active == false)
        #expect(server.activeGuestDropPin == nil)

        let session = server.startGuestDropSession()
        #expect(session.pin.count == 4)
        #expect(server.guestDropStatus.active == true)
        #expect(server.activeGuestDropPin == session.pin)

        let auth = server.guestDrop.authenticate(pin: session.pin, clientKey: "192.168.1.99")
        let issuedToken: String? = {
            if case .authenticated(let token, _, _) = auth { return token }
            return nil
        }()
        #expect(issuedToken != nil)
        #expect(server.guestDrop.isValidGuestToken(issuedToken) == true)

        server.revokeGuestDropSession()
        #expect(server.guestDropStatus.active == false)
        #expect(server.activeGuestDropPin == nil)
        #expect(server.guestDrop.isValidGuestToken(issuedToken) == false)
    }

    // MARK: - 6. AppState Production Engine Wiring

    @Test("AppState.shared exposes live mediaAndRemote, findMyPhone, macroDeck, and webCompanion engines")
    @MainActor
    func appStateExposesWiredContinuityEngines() {
        let state = AppState.shared
        #expect(state.mediaAndRemote.handledTypes.contains(.mediaState))
        #expect(state.findMyPhone.handledTypes.contains(.findPhoneAck))
        #expect(state.macroDeck.handledTypes.contains(.macroDeckTrigger))
        #expect(state.privacyShield.handledTypes.contains(.pairRevoke))
        #expect(LocalWebCompanionServer.webPort == 47980)
        #expect(state.webCompanion.guestDrop.maxUploadBytes == GuestDropSessionManager.defaultMaxUploadBytes)
    }
}
