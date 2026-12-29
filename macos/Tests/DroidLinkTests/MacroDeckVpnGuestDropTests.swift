// Built with DroidLink by Vaibhav Tripathi.

import DroidLinkCore
import Foundation
import Testing
@testable @preconcurrency import DroidLink

private final class Batch7CMockRouter: DroidLinkTransportRouter, @unchecked Sendable {
    struct RecordedMessage: Sendable {
        let type: MessageType
        let payloadData: Data
        let targetDeviceId: String?
    }

    let localDeviceId: String = "mac-batch7c-test"
    private let lock = NSLock()
    private var recorded: [RecordedMessage] = []

    func send<P: Codable & Sendable>(
        type: MessageType,
        payload: P,
        toDeviceId targetDeviceId: String?
    ) async throws {
        let data = try ProtocolCodec.encoder.encode(payload)
        lock.lock()
        recorded.append(RecordedMessage(type: type, payloadData: data, targetDeviceId: targetDeviceId))
        lock.unlock()
    }

    func snapshot() -> [RecordedMessage] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }
}

private final class DeterministicClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(start: Date = Date(timeIntervalSince1970: 1_750_000_000)) {
        self.current = start
    }

    func now() -> Date {
        lock.lock()
        defer { lock.unlock() }
        return current
    }

    func advance(seconds: TimeInterval) {
        lock.lock()
        current = current.addingTimeInterval(seconds)
        lock.unlock()
    }
}

@Suite("Batch 7C — Macro Deck, Direct VPN/P2P, Quick Toggles & Guest Drop")
struct MacroDeckVpnGuestDropTests {

    // MARK: - [FEAT-16] Macro Deck Allowlist & Live State Sync

    @Test("Macro Deck validator rejects arbitrary shell commands and metacharacters")
    func macroDeckRejectsShellInjection() {
        let allowedShortcuts: Set<String> = ["Morning Workspace"]

        let shellAttempt = MacroDeckAllowlistValidator.validate(
            actionKind: "shell",
            argument: "rm -rf /",
            allowedShortcuts: allowedShortcuts
        )
        if case .rejected = shellAttempt {
            // Expected
        } else {
            Issue.record("Expected arbitrary shell actionKind to be rejected")
        }

        let commandInjection = MacroDeckAllowlistValidator.validate(
            actionKind: "run_shortcut",
            argument: "Morning Workspace; open -a Calculator",
            allowedShortcuts: allowedShortcuts
        )
        if case .rejected = commandInjection {
            // Expected
        } else {
            Issue.record("Expected shell metacharacter shortcut argument to be rejected")
        }

        let subshellInjection = MacroDeckAllowlistValidator.validate(
            actionKind: "run_shortcut",
            argument: "$(whoami)",
            allowedShortcuts: allowedShortcuts
        )
        if case .rejected = subshellInjection {
            // Expected
        } else {
            Issue.record("Expected subshell injection shortcut argument to be rejected")
        }

        let unallowlistedShortcut = MacroDeckAllowlistValidator.validate(
            actionKind: "run_shortcut",
            argument: "Delete All Files",
            allowedShortcuts: allowedShortcuts
        )
        if case .rejected = unallowlistedShortcut {
            // Expected
        } else {
            Issue.record("Expected unallowlisted shortcut name to be rejected")
        }

        let validShortcut = MacroDeckAllowlistValidator.validate(
            actionKind: "run_shortcut",
            argument: "Morning Workspace",
            allowedShortcuts: allowedShortcuts
        )
        #expect(validShortcut == .allowed(action: .runAllowedShortcut, shortcutName: "Morning Workspace"))
    }

    @Test("MacroDeckActionExecutor executes allowlisted toggle and pushes live state acks")
    @MainActor
    func macroDeckExecutorUpdatesLiveBadgeAndRejectsUnknown() async throws {
        let router = Batch7CMockRouter()
        let suiteName = "droidlink.test.macro.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let executor = MacroDeckActionExecutor(
            router: router,
            defaults: defaults,
            initialAllowedShortcuts: ["Deploy Preview"],
            customPerformer: { action, shortcutName in
                switch action {
                case .toggleCaffeine:
                    return MacroDeckExecutionOutcome(success: true, isActive: true, feedbackMessage: "Caffeine ON")
                case .runAllowedShortcut:
                    return MacroDeckExecutionOutcome(success: true, isActive: nil, feedbackMessage: "Ran \(shortcutName ?? "")")
                default:
                    return MacroDeckExecutionOutcome(success: true, isActive: false, feedbackMessage: "OK")
                }
            }
        )

        let trigger = MacroDeckTriggerPayload(invocationId: "inv-1", deckId: "default", buttonId: "caffeine")
        let encoded = try ProtocolCodec.encode(type: .macroDeckTrigger, deviceId: "android-1", payload: trigger)
        let env = try ProtocolCodec.decodeRaw(from: encoded)
        await executor.handle(envelope: env)

        let sent = router.snapshot()
        #expect(sent.contains(where: { $0.type == .macroDeckResult }))
        #expect(sent.contains(where: { $0.type == .macroDeckState }))

        let caffeineBtn = executor.deckState.buttons.first(where: { $0.buttonId == "caffeine" })
        #expect(caffeineBtn?.isActive == true)
        #expect(caffeineBtn?.badgeText == "AWAKE")

        // Rejected arbitrary command must return success == false
        let badTrigger = MacroDeckTriggerPayload(invocationId: "inv-2", deckId: "default", buttonId: "bash -c whoami")
        let badResult = executor.executeTrigger(badTrigger)
        #expect(badResult.success == false)
    }

    // MARK: - [FEAT-11] Direct VPN/P2P vs LAN-Only Strict Mode Filtering

    @Test("VpnPeerEndpointResolver prioritizes USB -> LAN -> Tailscale -> WireGuard -> P2P when LAN-only is OFF and blocks VPN/P2P when ON")
    func vpnResolverStrictModeAndPrioritization() {
        let candidates: [NetworkEndpointDescriptor] = [
            NetworkEndpointDescriptor(mode: "p2p_ice", host: "203.0.113.45", port: 47921, priority: 40, interfaceName: "stun-udp"),
            NetworkEndpointDescriptor(mode: "mesh_vpn", host: "10.8.0.2", port: 47921, priority: 30, interfaceName: "utun4"),
            NetworkEndpointDescriptor(mode: "mesh_vpn", host: "100.88.12.5", port: 47921, priority: 25, interfaceName: "utun3"),
            NetworkEndpointDescriptor(mode: "wifi_lan", host: "192.168.1.42", port: 47921, priority: 20, interfaceName: "en0"),
            NetworkEndpointDescriptor(mode: "usb_tethering", host: "172.20.10.2", port: 47921, priority: 10, interfaceName: "en5"),
            NetworkEndpointDescriptor(mode: "p2p_ice", host: "derp1.tailscale.com", port: 443, priority: 50, interfaceName: "relay")
        ]

        // When lanOnlyStrictMode == false: USB -> LAN -> Tailscale -> WireGuard -> Direct P2P; cloud relay rejected
        let openOrder = VpnPeerEndpointResolver.resolvePrioritizedEndpoints(
            endpoints: candidates,
            lanOnlyStrictMode: false
        )
        #expect(openOrder.map(\.host) == [
            "172.20.10.2",
            "192.168.1.42",
            "100.88.12.5",
            "10.8.0.2",
            "203.0.113.45"
        ])
        #expect(!openOrder.contains(where: { $0.host.contains("tailscale.com") }))

        // When lanOnlyStrictMode == true: strictly USB + Local LAN only!
        let strictOrder = VpnPeerEndpointResolver.resolvePrioritizedEndpoints(
            endpoints: candidates,
            lanOnlyStrictMode: true
        )
        #expect(strictOrder.map(\.host) == ["172.20.10.2", "192.168.1.42"])
        #expect(!strictOrder.contains(where: { $0.host == "100.88.12.5" }))
        #expect(!strictOrder.contains(where: { $0.host == "10.8.0.2" }))
        #expect(!strictOrder.contains(where: { $0.host == "203.0.113.45" }))
    }

    // MARK: - [FEAT-21] Guest Drop Session Lifecycle, Brute-Force Throttling & Path Traversal

    @Test("GuestDropSessionManager enforces 600s expiry, constant-time PIN auth, brute-force lockout, and instant revoke")
    func guestDropExpiryLockoutAndRevoke() {
        let clock = DeterministicClock()
        let manager = GuestDropSessionManager(
            ttlSeconds: 600,
            maxUploadBytes: 1024 * 1024,
            maxFailedAttempts: 3,
            lockoutSeconds: 120,
            nowProvider: { clock.now() }
        )

        #expect(manager.publicStatus().active == false)
        #expect(manager.hasActiveExpiryTimer == false)

        let session = manager.startSession(scheduleWallClockTimer: false)
        #expect(session.pin.count == 4)
        #expect(session.sessionToken.count == 64)
        #expect(manager.publicStatus().active == true)
        #expect(manager.publicStatus().remainingSeconds == 600)

        // Wrong PIN brute-force throttling
        let wrongPin = session.pin == "0000" ? "9999" : "0000"
        #expect(manager.authenticate(pin: wrongPin, clientKey: "192.168.1.50") == .invalidPin(attemptsRemaining: 2))
        #expect(manager.authenticate(pin: wrongPin, clientKey: "192.168.1.50") == .invalidPin(attemptsRemaining: 1))
        if case .rateLimited(let retryAfter) = manager.authenticate(pin: wrongPin, clientKey: "192.168.1.50") {
            #expect(retryAfter == 120)
        } else {
            Issue.record("Expected rate limit after 3 failed PIN attempts")
        }

        // Even correct PIN must be blocked for locked-out client IP until lockout elapses
        if case .rateLimited = manager.authenticate(pin: session.pin, clientKey: "192.168.1.50") {
            // Expected
        } else {
            Issue.record("Expected locked-out client IP to remain rate-limited")
        }

        // Clean client IP authenticates successfully
        if case .authenticated(let token, _, let rem) = manager.authenticate(pin: session.pin, clientKey: "192.168.1.99") {
            #expect(token == session.sessionToken)
            #expect(rem == 600)
            #expect(manager.isValidGuestToken(token) == true)
        } else {
            Issue.record("Expected valid PIN from clean IP to authenticate")
        }

        // Advance 599s -> still active; advance 1 more second (600s total) -> expired!
        clock.advance(seconds: 599)
        #expect(manager.isValidGuestToken(session.sessionToken) == true)
        clock.advance(seconds: 1)
        #expect(manager.isValidGuestToken(session.sessionToken) == false)
        #expect(manager.publicStatus().active == false)

        // Instant revoke immediately invalidates new session
        let second = manager.startSession(scheduleWallClockTimer: false)
        #expect(manager.isValidGuestToken(second.sessionToken) == true)
        manager.revokeSession()
        #expect(manager.isValidGuestToken(second.sessionToken) == false)
        #expect(manager.publicStatus().active == false)
        #expect(manager.hasActiveExpiryTimer == false)
    }

    @Test("GuestDropSessionManager blocks path-traversal filenames and oversized uploads")
    func guestDropPathTraversalAndUploadLimit() {
        let manager = GuestDropSessionManager(maxUploadBytes: 4096)
        let rootDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("droidlink_guest_test_\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: rootDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let badNames = [
            "../etc/passwd",
            "..\\Windows\\System32\\cmd.exe",
            "sub/../../secret.txt",
            "%2e%2e%2fshadow",
            ".hidden_escape",
            "valid.txt\0.jpg",
            ""
        ]
        for bad in badNames {
            let validation = manager.validateGuestUpload(requestedFilename: bad, contentLength: 100, rootDirectory: rootDir)
            if case .rejected = validation {
                // Expected
            } else {
                Issue.record("Expected path-traversal/unsafe filename '\(bad)' to be rejected")
            }
        }

        let oversized = manager.validateGuestUpload(requestedFilename: "photo.jpg", contentLength: 8192, rootDirectory: rootDir)
        if case .rejected(let code, _) = oversized {
            #expect(code == 413)
        } else {
            Issue.record("Expected oversized upload to be rejected with HTTP 413")
        }

        let valid = manager.validateGuestUpload(requestedFilename: "vacation_photo.jpg", contentLength: 2048, rootDirectory: rootDir)
        if case .allowed(let url, let safeName) = valid {
            #expect(safeName == "vacation_photo.jpg")
            #expect(url.lastPathComponent == "vacation_photo.jpg")
        } else {
            Issue.record("Expected safe filename within limit to be allowed")
        }
    }

    // MARK: - [FEAT-13] macOS Menu Bar Quick Toggles Store

    @Test("MenuBarQuickTogglesStore persists custom ordering and visibility")
    @MainActor
    func menuBarQuickTogglesPersistence() {
        let suiteName = "droidlink.test.quicktoggles.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = MenuBarQuickTogglesStore(defaults: defaults, storageKey: "test_toggles")
        #expect(store.entries.count == MenuBarQuickToggleKind.allCases.count)

        store.moveDown(.clipboardPush)
        store.setVisible(false, for: .ecoProfile)

        let reloaded = MenuBarQuickTogglesStore(defaults: defaults, storageKey: "test_toggles")
        #expect(reloaded.entries[1].kind == .clipboardPush)
        #expect(reloaded.isVisible(.ecoProfile) == false)

        reloaded.resetDefaults()
        #expect(reloaded.entries[0].kind == .clipboardPush)
        #expect(reloaded.isVisible(.ecoProfile) == true)
    }
}
