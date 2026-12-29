// Built with DroidLink by Vaibhav Tripathi.

import CryptoKit
import DroidLinkCore
import Foundation
import Testing
@testable @preconcurrency import DroidLink

private final class Batch7BMockRouter: DroidLinkTransportRouter, @unchecked Sendable {
    struct RecordedMessage: Sendable {
        let type: MessageType
        let payloadData: Data
        let targetDeviceId: String?
    }

    let localDeviceId: String
    private let lock = NSLock()
    private var messages: [RecordedMessage] = []
    var onSend: (@Sendable (MessageType, Data, String?) -> Void)?

    init(localDeviceId: String = "mac-batch7b-test") {
        self.localDeviceId = localDeviceId
    }

    func send<P: Codable & Sendable>(
        type: MessageType,
        payload: P,
        toDeviceId targetDeviceId: String?
    ) async throws {
        let data = try ProtocolCodec.encoder.encode(payload)
        lock.lock()
        messages.append(RecordedMessage(type: type, payloadData: data, targetDeviceId: targetDeviceId))
        let handler = onSend
        lock.unlock()
        handler?(type, data, targetDeviceId)
    }

    func snapshot() -> [RecordedMessage] {
        lock.lock()
        defer { lock.unlock() }
        return messages
    }
}

private final class DeterministicMsClock: @unchecked Sendable {
    private let lock = NSLock()
    private var currentMs: Int64

    init(initialMs: Int64 = 1_750_000_000_000) {
        self.currentMs = initialMs
    }

    func nowMs() -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        return currentMs
    }

    func advance(byMs delta: Int64) {
        lock.lock()
        currentMs += delta
        lock.unlock()
    }
}

@MainActor
private final class MockLocalIpcProvider: LocalIpcServiceProvider {
    var connected: Bool = true
    var calledNumbers: [String] = []
    var sentSmsList: [(String, String)] = []
    var sentFiles: [URL] = []
    var launchedMirrors: [String?] = []
    var executedActions: [LocalIpcQuickAction] = []

    func currentStatusSnapshot() -> LocalIpcStatusSnapshot {
        LocalIpcStatusSnapshot(
            version: "3.1.0",
            connected: connected,
            peerName: "Pixel 9 Pro",
            peerDeviceId: "android-pixel-7b",
            transport: "Wi-Fi 6E · mTLS 1.3",
            mirrorActive: false,
            singleAppPackage: nil
        )
    }

    func searchContacts(query: String) -> [LocalIpcContactRecord] {
        let all = [
            LocalIpcContactRecord(name: "Aarav Sharma", phoneNumber: "+15550101", snippet: "See you at 5"),
            LocalIpcContactRecord(name: "Maya Patel", phoneNumber: "+15550202", snippet: "Sent the deck")
        ]
        let lowered = query.lowercased()
        guard !lowered.isEmpty else { return all }
        return all.filter { $0.name.lowercased().contains(lowered) || $0.phoneNumber.contains(lowered) }
    }

    func recentClipboardItems(limit: Int) -> [LocalIpcClipboardRecord] {
        Array([
            LocalIpcClipboardRecord(entryId: "clip-1", preview: "ssh-ed25519 AAAAC3Nza", mimeType: "text/plain"),
            LocalIpcClipboardRecord(entryId: "clip-2", preview: "https://droidlink.local", mimeType: "text/plain")
        ].prefix(limit))
    }

    func installedAndroidApps(query: String?) -> [LocalIpcAppRecord] {
        let all = [
            LocalIpcAppRecord(packageName: "com.whatsapp", appName: "WhatsApp"),
            LocalIpcAppRecord(packageName: "org.telegram.messenger", appName: "Telegram")
        ]
        guard let q = query?.lowercased(), !q.isEmpty else { return all }
        return all.filter { $0.appName.lowercased().contains(q) || $0.packageName.lowercased().contains(q) }
    }

    func placeCall(phoneNumber: String) -> Bool {
        calledNumbers.append(phoneNumber)
        return true
    }

    func sendSms(phoneNumber: String, body: String) -> Bool {
        sentSmsList.append((phoneNumber, body))
        return true
    }

    func sendLocalFile(url: URL) -> Bool {
        sentFiles.append(url)
        return true
    }

    func launchMirror(appPackage: String?) -> Bool {
        launchedMirrors.append(appPackage)
        return true
    }

    func performQuickAction(_ action: LocalIpcQuickAction) -> String {
        executedActions.append(action)
        return "Executed \(action.rawValue)"
    }
}

private func makeBatch7BEnvelope<P: Codable>(
    deviceId: String = "android-pixel-7b",
    type: MessageType,
    payload: P
) throws -> RawWireEnvelope {
    let encoded = try ProtocolCodec.encoder.encode(payload)
    let dict = try ProtocolCodec.decoder.decode([String: JSONValue].self, from: encoded)
    return RawWireEnvelope(deviceId: deviceId, type: type, payload: dict)
}

@Suite("Batch 7B — Biometric sudo/SSH Auth, Local IPC, CLI Parser & Single-App Mirror")
struct BiometricAuthAndIpcTests {

    // MARK: - [FEAT-8] 30s Nonce Expiry, Single-Use Replay & ECDSA P-256 Pin Verification

    @Test("BiometricAuthChallengeTracker verifies valid ECDSA P-256 signature and rejects replay immediately")
    func testBiometricChallengeVerifyAndReplayRejection() throws {
        let clock = DeterministicMsClock(initialMs: 1_750_000_000_000)
        let tracker = BiometricAuthChallengeTracker(
            challengeLifetimeMs: 30_000,
            nowMsProvider: { clock.nowMs() }
        )

        let peerKey = P256.Signing.PrivateKey()
        let certDER = try DroidLinkX509Builder.buildECDSAP256Certificate(
            privateKey: peerKey,
            commonName: "DroidLink-Android-Test"
        )
        let certFp = DroidLinkCrypto.sha256Hex(certDER, uppercase: false)

        let challenge = tracker.issueChallenge(
            kind: .sudo,
            commandSummary: "/usr/bin/apt-get update | ignored-pipe",
            hostName: "MacBook-Pro.local",
            userName: "vaibhav",
            targetDeviceId: "android-pixel-7b",
            challengeId: "chal-valid-001"
        )
        #expect(challenge.expiresAtMs == clock.nowMs() + 30_000)
        #expect(!challenge.commandSummary.contains("|"))

        // Advance 12 seconds (well within 30s window) and sign with pinned peer ECDSA P-256 key
        clock.advance(byMs: 12_000)
        let sigB64 = try BiometricAuthCrypto.signChallengeForTesting(challenge, privateKey: peerKey)
        let response = BioAuthResponsePayload(
            challengeId: challenge.challengeId,
            approved: true,
            signatureBase64URL: sigB64,
            publicKeyFingerprint: certFp,
            biometricMethod: "biometric_strong"
        )

        let firstResult = tracker.verifyAndConsume(
            response: response,
            pinnedCertificateDER: certDER,
            expectedFingerprintHex: certFp
        )
        if case .success(let verified) = firstResult {
            #expect(verified.challengeId == "chal-valid-001")
        } else {
            Issue.record("Expected first valid ECDSA P-256 signature verification to succeed, got: \(firstResult)")
        }

        // Exact same response replayed -> must be rejected as nonceReplayDetected
        let replayResult = tracker.verifyAndConsume(
            response: response,
            pinnedCertificateDER: certDER,
            expectedFingerprintHex: certFp
        )
        #expect(replayResult == .failure(.nonceReplayDetected))

        // Re-issuing with an already-consumed nonce must also fail replay detection
        let recycledNonceChallenge = tracker.issueChallenge(
            kind: .ssh,
            commandSummary: "ssh-add ~/.ssh/id_ed25519",
            hostName: "MacBook-Pro.local",
            userName: "vaibhav",
            targetDeviceId: "android-pixel-7b",
            challengeId: "chal-recycled-nonce-002",
            nonceBase64URL: challenge.nonceBase64URL
        )
        let recycledSig = try BiometricAuthCrypto.signChallengeForTesting(recycledNonceChallenge, privateKey: peerKey)
        let recycledRes = tracker.verifyAndConsume(
            response: BioAuthResponsePayload(
                challengeId: recycledNonceChallenge.challengeId,
                approved: true,
                signatureBase64URL: recycledSig,
                publicKeyFingerprint: certFp,
                biometricMethod: "biometric_strong"
            ),
            pinnedCertificateDER: certDER,
            expectedFingerprintHex: certFp
        )
        #expect(recycledRes == .failure(.nonceReplayDetected))
    }

    @Test("BiometricAuthChallengeTracker rejects challenges past the 30-second expiry window")
    func testBiometricChallenge30SecondExpiry() throws {
        let clock = DeterministicMsClock(initialMs: 1_750_000_000_000)
        let tracker = BiometricAuthChallengeTracker(
            challengeLifetimeMs: 30_000,
            nowMsProvider: { clock.nowMs() }
        )

        let peerKey = P256.Signing.PrivateKey()
        let certDER = try DroidLinkX509Builder.buildECDSAP256Certificate(
            privateKey: peerKey,
            commonName: "DroidLink-Android-Expiry"
        )
        let certFp = DroidLinkCrypto.sha256Hex(certDER, uppercase: false)

        let challenge = tracker.issueChallenge(
            kind: .ssh,
            commandSummary: "git push origin main",
            hostName: "Mac-Studio",
            userName: "vaibhav",
            targetDeviceId: "android-pixel-7b",
            challengeId: "chal-expired-001"
        )
        let sigB64 = try BiometricAuthCrypto.signChallengeForTesting(challenge, privateKey: peerKey)

        // Advance past 30,000 ms (30.001s)
        clock.advance(byMs: 30_001)

        let result = tracker.verifyAndConsume(
            response: BioAuthResponsePayload(
                challengeId: challenge.challengeId,
                approved: true,
                signatureBase64URL: sigB64,
                publicKeyFingerprint: certFp,
                biometricMethod: "biometric_strong"
            ),
            pinnedCertificateDER: certDER,
            expectedFingerprintHex: certFp
        )
        #expect(result == .failure(.challengeExpired))
    }

    @Test("BiometricAuthCrypto rejects wrong ECDSA P-256 key, tampered command, and fingerprint mismatch")
    func testBiometricCryptoTamperAndKeyRejection() throws {
        let validKey = P256.Signing.PrivateKey()
        let attackerKey = P256.Signing.PrivateKey()
        let validCertDER = try DroidLinkX509Builder.buildECDSAP256Certificate(
            privateKey: validKey,
            commonName: "DroidLink-Valid"
        )
        let validFp = DroidLinkCrypto.sha256Hex(validCertDER, uppercase: false)

        let challenge = BioAuthChallengePayload(
            challengeId: "chal-crypto-001",
            kind: "sudo",
            promptTitle: "Approve macOS sudo Command",
            commandSummary: "sudo brew upgrade",
            hostName: "MacBook-Pro",
            userName: "vaibhav",
            nonceBase64URL: BiometricAuthCrypto.generateNonceBase64URL(),
            expiresAtMs: 1_750_000_030_000
        )

        // 1. Signed with attacker key -> invalidSignature
        let attackerSig = try BiometricAuthCrypto.signChallengeForTesting(challenge, privateKey: attackerKey)
        let wrongKeyRes = BiometricAuthCrypto.verifySignature(
            challenge: challenge,
            response: BioAuthResponsePayload(
                challengeId: challenge.challengeId,
                approved: true,
                signatureBase64URL: attackerSig,
                publicKeyFingerprint: validFp,
                biometricMethod: "biometric_strong"
            ),
            pinnedCertificateDER: validCertDER,
            expectedFingerprintHex: validFp
        )
        if case .failure(.invalidSignature) = wrongKeyRes {
            // expected
        } else {
            Issue.record("Expected .failure(.invalidSignature), got \(wrongKeyRes)")
        }

        // 2. Valid signature over a different command -> invalidSignature
        let tamperedChallenge = BioAuthChallengePayload(
            challengeId: challenge.challengeId,
            kind: challenge.kind,
            promptTitle: challenge.promptTitle,
            commandSummary: "sudo rm -rf /",
            hostName: challenge.hostName,
            userName: challenge.userName,
            nonceBase64URL: challenge.nonceBase64URL,
            expiresAtMs: challenge.expiresAtMs
        )
        let validSig = try BiometricAuthCrypto.signChallengeForTesting(challenge, privateKey: validKey)
        let tamperedRes = BiometricAuthCrypto.verifySignature(
            challenge: tamperedChallenge,
            response: BioAuthResponsePayload(
                challengeId: challenge.challengeId,
                approved: true,
                signatureBase64URL: validSig,
                publicKeyFingerprint: validFp,
                biometricMethod: "biometric_strong"
            ),
            pinnedCertificateDER: validCertDER,
            expectedFingerprintHex: validFp
        )
        if case .failure(.invalidSignature) = tamperedRes {
            // expected
        } else {
            Issue.record("Expected .failure(.invalidSignature), got \(tamperedRes)")
        }

        // 3. Fingerprint mismatch -> fingerprintMismatch
        let fpMismatch = BiometricAuthCrypto.verifySignature(
            challenge: challenge,
            response: BioAuthResponsePayload(
                challengeId: challenge.challengeId,
                approved: true,
                signatureBase64URL: validSig,
                publicKeyFingerprint: String(repeating: "a", count: 64),
                biometricMethod: "biometric_strong"
            ),
            pinnedCertificateDER: validCertDER,
            expectedFingerprintHex: validFp
        )
        if case .failure(.fingerprintMismatch) = fpMismatch {
            // expected
        } else {
            Issue.record("Expected .failure(.fingerprintMismatch), got \(fpMismatch)")
        }
    }

    @Test("BiometricAuthSocketServer enforces BLE proximity RSSI threshold and completes mTLS challenge handshake")
    @MainActor
    func testBiometricAuthSocketServerProximityAndHandshake() async throws {
        let router = Batch7BMockRouter()
        let peerKey = P256.Signing.PrivateKey()
        let certDER = try DroidLinkX509Builder.buildECDSAP256Certificate(
            privateKey: peerKey,
            commonName: "DroidLink-Pixel"
        )
        let certFp = DroidLinkCrypto.sha256Hex(certDER, uppercase: false)

        let server = BiometricAuthSocketServer(router: router)
        server.targetDeviceIdProvider = { "android-pixel-7b" }
        server.peerCertificateProvider = { devId in
            BiometricAuthSocketServer.PeerCertificateMaterial(
                deviceId: devId,
                certificateDER: certDER,
                sha256Fingerprint: certFp
            )
        }
        server.requireProximityRssi = true
        server.minimumProximityRssiDbm = -68.0

        // 1. Phone is too far (-84 dBm) -> blocked cleanly with password fallback
        server.proximitySnapshotProvider = { _ in
            ProximityRssiSnapshot(peerDeviceId: "android-pixel-7b", filteredRssiDbm: -84.0, updatedAtMs: 1_000)
        }
        let blocked = await server.evaluateRequest(
            BiometricAuthSocketRequest(kind: .sudo, commandSummary: "sudo dscacheutil -flushcache")
        )
        #expect(blocked.approved == false)
        #expect(blocked.fallbackToPassword == true)
        #expect(blocked.reason.contains("BLE proximity"))

        // 2. Phone is right next to Mac (-52 dBm) -> sends challenge and approves on signed response
        server.proximitySnapshotProvider = { _ in
            ProximityRssiSnapshot(peerDeviceId: "android-pixel-7b", filteredRssiDbm: -52.0, updatedAtMs: 1_000)
        }
        router.onSend = { type, data, _ in
            guard type == .bioAuthChallenge,
                  let sentChallenge = try? ProtocolCodec.decoder.decode(BioAuthChallengePayload.self, from: data),
                  let sig = try? BiometricAuthCrypto.signChallengeForTesting(sentChallenge, privateKey: peerKey) else {
                return
            }
            let reply = BioAuthResponsePayload(
                challengeId: sentChallenge.challengeId,
                approved: true,
                signatureBase64URL: sig,
                publicKeyFingerprint: certFp,
                biometricMethod: "biometric_strong"
            )
            Task { @MainActor in
                if let env = try? makeBatch7BEnvelope(type: .bioAuthResponse, payload: reply) {
                    await server.handle(envelope: env)
                }
            }
        }

        let approved = await server.evaluateRequest(
            BiometricAuthSocketRequest(kind: .ssh, commandSummary: "ssh prod-bastion"),
            timeoutSeconds: 5.0
        )
        #expect(approved.approved == true)
        #expect(approved.fallbackToPassword == false)
        #expect(approved.biometricMethod == "biometric_strong")
    }

    // MARK: - [FEAT-9] Local IPC Allowlist, Token Security, Command Palette Search & CLI Parser

    @Test("LocalIpcAllowlistValidator enforces strict Android package, phone number, and quick action allowlists")
    func testLocalIpcAllowlistValidation() {
        #expect(LocalIpcAllowlistValidator.isValidAndroidPackageName("com.whatsapp") == true)
        #expect(LocalIpcAllowlistValidator.isValidAndroidPackageName("org.telegram.messenger_beta") == true)
        #expect(LocalIpcAllowlistValidator.isValidAndroidPackageName("singleword") == false)
        #expect(LocalIpcAllowlistValidator.isValidAndroidPackageName("com.bad;rm -rf /") == false)
        #expect(LocalIpcAllowlistValidator.isValidAndroidPackageName("../etc/passwd") == false)
        #expect(LocalIpcAllowlistValidator.isValidAndroidPackageName("com..empty") == false)

        #expect(LocalIpcAllowlistValidator.isValidPhoneNumber("+1 (555) 123-4567") == true)
        #expect(LocalIpcAllowlistValidator.isValidPhoneNumber("911") == true)
        #expect(LocalIpcAllowlistValidator.isValidPhoneNumber("12") == false)
        #expect(LocalIpcAllowlistValidator.isValidPhoneNumber("+1555;whoami") == false)

        #expect(LocalIpcAllowlistValidator.validateQuickAction("lock-mac") == .lockMac)
        #expect(LocalIpcAllowlistValidator.validateQuickAction("RING_PHONE") == .ringPhone)
        #expect(LocalIpcAllowlistValidator.validateQuickAction("scan_document") == .scanDocument)
        #expect(LocalIpcAllowlistValidator.validateQuickAction("exec_shell") == nil)
    }

    @Test("DroidLinkCliArgumentParser parses all CLI commands and rejects invalid packages, numbers, and flags")
    func testDroidLinkCliArgumentParsing() {
        #expect(DroidLinkCliArgumentParser.parse(["status", "--json"]) == .success(
            DroidLinkCliParsedInvocation(command: .status, jsonOutput: true)
        ))
        #expect(DroidLinkCliArgumentParser.parse(["contacts", "Maya", "Patel"]) == .success(
            DroidLinkCliParsedInvocation(command: .contacts(query: "Maya Patel"), jsonOutput: false)
        ))
        #expect(DroidLinkCliArgumentParser.parse(["clipboard"]) == .success(
            DroidLinkCliParsedInvocation(command: .clipboard, jsonOutput: false)
        ))
        #expect(DroidLinkCliArgumentParser.parse(["call", "+15550101"]) == .success(
            DroidLinkCliParsedInvocation(command: .call(number: "+15550101"), jsonOutput: false)
        ))
        #expect(DroidLinkCliArgumentParser.parse(["sms", "+15550101", "On", "my", "way"]) == .success(
            DroidLinkCliParsedInvocation(command: .sms(number: "+15550101", text: "On my way"), jsonOutput: false)
        ))
        #expect(DroidLinkCliArgumentParser.parse(["send", "/tmp/report.pdf"]) == .success(
            DroidLinkCliParsedInvocation(command: .send(filePath: "/tmp/report.pdf"), jsonOutput: false)
        ))
        #expect(DroidLinkCliArgumentParser.parse(["mirror"]) == .success(
            DroidLinkCliParsedInvocation(command: .mirror(appPackage: nil), jsonOutput: false)
        ))
        #expect(DroidLinkCliArgumentParser.parse(["mirror", "--app", "com.whatsapp", "-j"]) == .success(
            DroidLinkCliParsedInvocation(command: .mirror(appPackage: "com.whatsapp"), jsonOutput: true)
        ))
        #expect(DroidLinkCliArgumentParser.parse(["mirror", "--app=org.telegram.messenger"]) == .success(
            DroidLinkCliParsedInvocation(command: .mirror(appPackage: "org.telegram.messenger"), jsonOutput: false)
        ))
        #expect(DroidLinkCliArgumentParser.parse(["action", "ring-phone"]) == .success(
            DroidLinkCliParsedInvocation(command: .action(.ringPhone), jsonOutput: false)
        ))

        // Invalid inputs strictly rejected
        #expect(DroidLinkCliArgumentParser.parse([]) == .failure(.emptyArguments))
        #expect(DroidLinkCliArgumentParser.parse(["eval"]) == .failure(.unknownCommand("eval")))
        #expect(DroidLinkCliArgumentParser.parse(["mirror", "--app", "com.evil;id"]) == .failure(.invalidPackageName("com.evil;id")))
        #expect(DroidLinkCliArgumentParser.parse(["call", "not-a-number"]) == .failure(.invalidPhoneNumber("not-a-number")))
        #expect(DroidLinkCliArgumentParser.parse(["action", "shutdown_mac"]) == .failure(.invalidActionName("shutdown_mac")))
    }

    @Test("LocalIpcBridgeServer authenticates session tokens, validates allowlists, and powers Cmd+K live search")
    @MainActor
    func testLocalIpcBridgeServerRequestsAndLiveSearch() async throws {
        let router = Batch7BMockRouter()
        let provider = MockLocalIpcProvider()
        let server = LocalIpcBridgeServer(router: router)
        server.serviceProvider = provider

        let token = server.currentSessionToken

        // 1. Wrong session token rejected
        let unauthorized = server.processRequest(LocalIpcRequest(token: "bad-token", command: "status"))
        #expect(unauthorized.ok == false)
        #expect(unauthorized.message.contains("Unauthorized"))

        // 2. Valid status + contacts + clipboard + apps + mirror + quick action
        let statusRes = server.processRequest(LocalIpcRequest(token: token, command: "status"))
        #expect(statusRes.ok == true)
        #expect(statusRes.status?.peerName == "Pixel 9 Pro")

        let contactsRes = server.processRequest(LocalIpcRequest(token: token, command: "contacts", query: "Maya"))
        #expect(contactsRes.ok == true)
        #expect(contactsRes.contacts?.count == 1)
        #expect(contactsRes.contacts?.first?.phoneNumber == "+15550202")

        let mirrorInvalid = server.processRequest(LocalIpcRequest(token: token, command: "mirror", appPackage: "bad pkg"))
        #expect(mirrorInvalid.ok == false)

        let mirrorValid = server.processRequest(LocalIpcRequest(token: token, command: "mirror", appPackage: "com.whatsapp"))
        #expect(mirrorValid.ok == true)
        #expect(provider.launchedMirrors == ["com.whatsapp"])

        let actionInvalid = server.processRequest(LocalIpcRequest(token: token, command: "action", actionName: "rm_rf"))
        #expect(actionInvalid.ok == false)

        let actionValid = server.processRequest(LocalIpcRequest(token: token, command: "action", actionName: "ring_phone"))
        #expect(actionValid.ok == true)
        #expect(provider.executedActions == [.ringPhone])

        // 3. Cmd+K live search returns contacts, clipboard, installed apps, and quick actions
        let liveResults = server.liveSearchItems(query: "WhatsApp")
        #expect(liveResults.contains(where: { $0.id == "app.com.whatsapp" }))

        // 4. Incoming Single-App Mirror status updates server published state
        let statusEnv = try makeBatch7BEnvelope(
            type: .singleAppMirrorStatus,
            payload: SingleAppMirrorStatusPayload(
                sessionId: "sess-app-1",
                packageName: "com.whatsapp",
                active: true,
                width: 1080,
                height: 1920,
                fallbackFullScreen: true
            )
        )
        await server.handle(envelope: statusEnv)
        #expect(server.activeSingleAppMirror?.packageName == "com.whatsapp")
        #expect(server.activeSingleAppMirror?.active == true)
    }
}
