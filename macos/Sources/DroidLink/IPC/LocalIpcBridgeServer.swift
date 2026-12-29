// Built with DroidLink by Vaibhav Tripathi.

import Combine
import DroidLinkCore
import Foundation
#if canImport(AppKit)
import AppKit
#endif
#if canImport(Darwin)
import Darwin
#endif
#if canImport(Security)
import Security
#endif

// MARK: - Strict Command & Parameter Allowlists (`[FEAT-9]`)

public enum LocalIpcCommand: String, Codable, CaseIterable, Equatable, Sendable {
    case status = "status"
    case contacts = "contacts"
    case clipboard = "clipboard"
    case apps = "apps"
    case call = "call"
    case sms = "sms"
    case send = "send"
    case mirror = "mirror"
    case action = "action"
}

public enum LocalIpcQuickAction: String, Codable, CaseIterable, Equatable, Sendable {
    case lockMac = "lock_mac"
    case ringPhone = "ring_phone"
    case scanDocument = "scan_document"
    case toggleBlackout = "toggle_blackout"
    case sendClipboard = "send_clipboard"
    case toggleHotspot = "toggle_hotspot"
    case refreshApps = "refresh_apps"

    public var displayTitle: String {
        switch self {
        case .lockMac: return "Lock Mac"
        case .ringPhone: return "Ring / Find My Phone"
        case .scanDocument: return "Scan Document from Phone"
        case .toggleBlackout: return "Toggle Privacy Blackout Shield"
        case .sendClipboard: return "Send Mac Clipboard to Phone"
        case .toggleHotspot: return "Toggle Instant Hotspot Bridge"
        case .refreshApps: return "Refresh Installed Android Apps"
        }
    }
}

public enum LocalIpcAllowlistValidator {
    public static func isValidAndroidPackageName(_ packageName: String) -> Bool {
        let trimmed = packageName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 3, trimmed.count <= 160 else { return false }
        let segments = trimmed.split(separator: ".", omittingEmptySubsequences: false)
        guard segments.count >= 2 else { return false }
        for seg in segments {
            guard let first = seg.first,
                  (first >= "a" && first <= "z") || (first >= "A" && first <= "Z") else {
                return false
            }
            for ch in seg {
                let ok = (ch >= "a" && ch <= "z")
                    || (ch >= "A" && ch <= "Z")
                    || (ch >= "0" && ch <= "9")
                    || ch == "_"
                if !ok { return false }
            }
        }
        return true
    }

    public static func isValidPhoneNumber(_ number: String) -> Bool {
        let trimmed = number.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 32 else { return false }
        var digitCount = 0
        for (idx, ch) in trimmed.enumerated() {
            if ch >= "0" && ch <= "9" {
                digitCount += 1
            } else if ch == "+" && idx == 0 {
                continue
            } else if ch == " " || ch == "-" || ch == "(" || ch == ")" {
                continue
            } else {
                return false
            }
        }
        return digitCount >= 3
    }

    public static func validateQuickAction(_ rawName: String) -> LocalIpcQuickAction? {
        let normalized = rawName
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "-", with: "_")
        return LocalIpcQuickAction(rawValue: normalized)
    }

    public static func sanitizeQuery(_ raw: String, maxLength: Int = 128) -> String {
        let filtered = raw.unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0x7F }
        return String(String(String.UnicodeScalarView(filtered)).trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxLength))
    }

    public static func validateLocalFileURL(_ rawPath: String, requireExists: Bool = true) -> URL? {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 1024, !trimmed.contains("\0") else { return nil }
        let expanded = (trimmed as NSString).expandingTildeInPath
        let url = URL(fileURLWithPath: expanded).standardizedFileURL
        if requireExists {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue else {
                return nil
            }
        }
        return url
    }
}

// MARK: - CLI Argument Parser (Deterministic, Tested Directly by DroidLinkTests)

public enum DroidLinkCliCommand: Equatable, Sendable {
    case status
    case contacts(query: String)
    case clipboard
    case apps(query: String?)
    case call(number: String)
    case sms(number: String, text: String)
    case send(filePath: String)
    case mirror(appPackage: String?)
    case action(LocalIpcQuickAction)
}

public struct DroidLinkCliParsedInvocation: Equatable, Sendable {
    public let command: DroidLinkCliCommand
    public let jsonOutput: Bool

    public init(command: DroidLinkCliCommand, jsonOutput: Bool) {
        self.command = command
        self.jsonOutput = jsonOutput
    }
}

public enum DroidLinkCliParseError: Error, Equatable, LocalizedError, Sendable {
    case emptyArguments
    case unknownCommand(String)
    case missingArgument(String)
    case invalidPackageName(String)
    case invalidPhoneNumber(String)
    case invalidActionName(String)
    case unexpectedFlag(String)

    public var errorDescription: String? {
        switch self {
        case .emptyArguments: return "Missing command. Supported: status, contacts, clipboard, apps, call, sms, send, mirror, action."
        case .unknownCommand(let c): return "Unknown command '\(c)'."
        case .missingArgument(let m): return "Missing required argument: \(m)."
        case .invalidPackageName(let p): return "Invalid Android package name '\(p)'."
        case .invalidPhoneNumber(let n): return "Invalid phone number '\(n)'."
        case .invalidActionName(let a): return "Unknown quick action '\(a)'. Allowed: \(LocalIpcQuickAction.allCases.map(\.rawValue).joined(separator: ", "))."
        case .unexpectedFlag(let f): return "Unsupported option '\(f)'."
        }
    }
}

public enum DroidLinkCliArgumentParser {
    /// Parses CLI arguments excluding argv[0].
    public static func parse(_ rawArguments: [String]) -> Result<DroidLinkCliParsedInvocation, DroidLinkCliParseError> {
        var jsonOutput = false
        var positional: [String] = []
        var idx = 0
        while idx < rawArguments.count {
            let arg = rawArguments[idx]
            if arg == "--json" || arg == "-j" {
                jsonOutput = true
                idx += 1
            } else {
                positional.append(arg)
                idx += 1
            }
        }

        guard let cmd = positional.first?.lowercased() else {
            return .failure(.emptyArguments)
        }
        let rest = Array(positional.dropFirst())

        switch cmd {
        case "status":
            guard rest.isEmpty else { return .failure(.unexpectedFlag(rest[0])) }
            return .success(DroidLinkCliParsedInvocation(command: .status, jsonOutput: jsonOutput))

        case "contacts":
            let query = LocalIpcAllowlistValidator.sanitizeQuery(rest.joined(separator: " "))
            return .success(DroidLinkCliParsedInvocation(command: .contacts(query: query), jsonOutput: jsonOutput))

        case "clipboard":
            guard rest.isEmpty else { return .failure(.unexpectedFlag(rest[0])) }
            return .success(DroidLinkCliParsedInvocation(command: .clipboard, jsonOutput: jsonOutput))

        case "apps":
            let query = rest.isEmpty ? nil : LocalIpcAllowlistValidator.sanitizeQuery(rest.joined(separator: " "))
            return .success(DroidLinkCliParsedInvocation(command: .apps(query: query), jsonOutput: jsonOutput))

        case "call":
            guard let number = rest.first, rest.count == 1 else {
                return .failure(.missingArgument("call <number>"))
            }
            guard LocalIpcAllowlistValidator.isValidPhoneNumber(number) else {
                return .failure(.invalidPhoneNumber(number))
            }
            return .success(DroidLinkCliParsedInvocation(command: .call(number: number), jsonOutput: jsonOutput))

        case "sms":
            guard rest.count >= 2 else {
                return .failure(.missingArgument("sms <number> <text>"))
            }
            let number = rest[0]
            guard LocalIpcAllowlistValidator.isValidPhoneNumber(number) else {
                return .failure(.invalidPhoneNumber(number))
            }
            let text = rest.dropFirst().joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else {
                return .failure(.missingArgument("sms message text"))
            }
            return .success(DroidLinkCliParsedInvocation(command: .sms(number: number, text: text), jsonOutput: jsonOutput))

        case "send":
            guard let path = rest.first, rest.count == 1, !path.isEmpty else {
                return .failure(.missingArgument("send <file>"))
            }
            return .success(DroidLinkCliParsedInvocation(command: .send(filePath: path), jsonOutput: jsonOutput))

        case "mirror":
            if rest.isEmpty {
                return .success(DroidLinkCliParsedInvocation(command: .mirror(appPackage: nil), jsonOutput: jsonOutput))
            }
            if rest.count == 2 && (rest[0] == "--app" || rest[0] == "-a") {
                let pkg = rest[1]
                guard LocalIpcAllowlistValidator.isValidAndroidPackageName(pkg) else {
                    return .failure(.invalidPackageName(pkg))
                }
                return .success(DroidLinkCliParsedInvocation(command: .mirror(appPackage: pkg), jsonOutput: jsonOutput))
            }
            if rest.count == 1 && rest[0].hasPrefix("--app=") {
                let pkg = String(rest[0].dropFirst("--app=".count))
                guard LocalIpcAllowlistValidator.isValidAndroidPackageName(pkg) else {
                    return .failure(.invalidPackageName(pkg))
                }
                return .success(DroidLinkCliParsedInvocation(command: .mirror(appPackage: pkg), jsonOutput: jsonOutput))
            }
            return .failure(.unexpectedFlag(rest[0]))

        case "action":
            guard let rawAction = rest.first, rest.count == 1 else {
                return .failure(.missingArgument("action <name>"))
            }
            guard let validated = LocalIpcAllowlistValidator.validateQuickAction(rawAction) else {
                return .failure(.invalidActionName(rawAction))
            }
            return .success(DroidLinkCliParsedInvocation(command: .action(validated), jsonOutput: jsonOutput))

        default:
            return .failure(.unknownCommand(cmd))
        }
    }
}

// MARK: - Local IPC Wire Envelope (`ipc.sock` JSON Line Protocol)

public struct LocalIpcRequest: Codable, Equatable, Sendable {
    public let token: String
    public let command: String
    public let query: String?
    public let number: String?
    public let text: String?
    public let filePath: String?
    public let appPackage: String?
    public let actionName: String?

    public init(
        token: String,
        command: String,
        query: String? = nil,
        number: String? = nil,
        text: String? = nil,
        filePath: String? = nil,
        appPackage: String? = nil,
        actionName: String? = nil
    ) {
        self.token = token
        self.command = command
        self.query = query
        self.number = number
        self.text = text
        self.filePath = filePath
        self.appPackage = appPackage
        self.actionName = actionName
    }
}

public struct LocalIpcContactRecord: Codable, Equatable, Identifiable, Sendable {
    public var id: String { phoneNumber }
    public let name: String
    public let phoneNumber: String
    public let snippet: String?

    public init(name: String, phoneNumber: String, snippet: String? = nil) {
        self.name = name
        self.phoneNumber = phoneNumber
        self.snippet = snippet
    }
}

public struct LocalIpcClipboardRecord: Codable, Equatable, Identifiable, Sendable {
    public var id: String { entryId }
    public let entryId: String
    public let preview: String
    public let mimeType: String

    public init(entryId: String, preview: String, mimeType: String = "text/plain") {
        self.entryId = entryId
        self.preview = preview
        self.mimeType = mimeType
    }
}

public struct LocalIpcAppRecord: Codable, Equatable, Identifiable, Sendable {
    public var id: String { packageName }
    public let packageName: String
    public let appName: String

    public init(packageName: String, appName: String) {
        self.packageName = packageName
        self.appName = appName
    }
}

public struct LocalIpcStatusSnapshot: Codable, Equatable, Sendable {
    public let version: String
    public let connected: Bool
    public let peerName: String?
    public let peerDeviceId: String?
    public let transport: String
    public let mirrorActive: Bool
    public let singleAppPackage: String?

    public init(
        version: String = "3.1.0",
        connected: Bool,
        peerName: String?,
        peerDeviceId: String?,
        transport: String,
        mirrorActive: Bool,
        singleAppPackage: String? = nil
    ) {
        self.version = version
        self.connected = connected
        self.peerName = peerName
        self.peerDeviceId = peerDeviceId
        self.transport = transport
        self.mirrorActive = mirrorActive
        self.singleAppPackage = singleAppPackage
    }
}

public struct LocalIpcResponse: Codable, Equatable, Sendable {
    public let ok: Bool
    public let command: String
    public let message: String
    public let status: LocalIpcStatusSnapshot?
    public let contacts: [LocalIpcContactRecord]?
    public let clipboard: [LocalIpcClipboardRecord]?
    public let apps: [LocalIpcAppRecord]?

    public init(
        ok: Bool,
        command: String,
        message: String,
        status: LocalIpcStatusSnapshot? = nil,
        contacts: [LocalIpcContactRecord]? = nil,
        clipboard: [LocalIpcClipboardRecord]? = nil,
        apps: [LocalIpcAppRecord]? = nil
    ) {
        self.ok = ok
        self.command = command
        self.message = message
        self.status = status
        self.contacts = contacts
        self.clipboard = clipboard
        self.apps = apps
    }
}

// MARK: - Bridge Service Provider Protocol (Shared by CLI, Raycast, AppIntents & Cmd+K Palette)

@MainActor
public protocol LocalIpcServiceProvider: AnyObject {
    func currentStatusSnapshot() -> LocalIpcStatusSnapshot
    func searchContacts(query: String) -> [LocalIpcContactRecord]
    func recentClipboardItems(limit: Int) -> [LocalIpcClipboardRecord]
    func installedAndroidApps(query: String?) -> [LocalIpcAppRecord]
    func placeCall(phoneNumber: String) -> Bool
    func sendSms(phoneNumber: String, body: String) -> Bool
    func sendLocalFile(url: URL) -> Bool
    func launchMirror(appPackage: String?) -> Bool
    func performQuickAction(_ action: LocalIpcQuickAction) -> String
}

// MARK: - Shared AppIntents & Live Action Router

@MainActor
public final class LocalIpcActionRouter {
    public static let shared = LocalIpcActionRouter()
    public weak var provider: LocalIpcServiceProvider?

    private init() {}

    public func performQuickAction(_ action: LocalIpcQuickAction) -> String {
        if action == .lockMac && provider == nil {
            MacScreenLockExecutor.lockScreenNow()
            return "Mac screen locked."
        }
        guard let provider else {
            return "DroidLink host is not active."
        }
        return provider.performQuickAction(action)
    }

    public func launchSingleAppMirror(packageName: String) -> (ok: Bool, message: String) {
        guard LocalIpcAllowlistValidator.isValidAndroidPackageName(packageName) else {
            return (false, "Invalid Android package name '\(packageName)'.")
        }
        guard let provider else {
            return (false, "DroidLink host is not active.")
        }
        let launched = provider.launchMirror(appPackage: packageName)
        return (launched, launched ? "Requested Single-App Mirror for \(packageName)." : "No connected Android device.")
    }
}

// MARK: - Authenticated Local Unix-Domain Socket Bridge (`ipc.sock`, `0600` + Per-Session Token)

@MainActor
public final class LocalIpcBridgeServer: ObservableObject, DroidLinkFeatureModule {
    @Published public private(set) var isListening: Bool = false
    @Published public private(set) var activeSingleAppMirror: SingleAppMirrorStatusPayload?
    @Published public private(set) var lastIpcStatusMessage: String = "Local IPC bridge standby"

    public let handledTypes: Set<MessageType> = [.singleAppMirrorStatus]
    public let socketURL: URL
    public let tokenURL: URL
    public weak var serviceProvider: LocalIpcServiceProvider?

    private weak var router: DroidLinkTransportRouter?
    private let sessionToken: String
    private let acceptQueue = DispatchQueue(label: "com.droidlink.local.ipc.sock", qos: .userInitiated)
    private nonisolated(unsafe) var serverFd: Int32 = -1
    private nonisolated(unsafe) var acceptSource: DispatchSourceRead?

    public init(
        router: DroidLinkTransportRouter? = nil,
        socketURL: URL? = nil,
        tokenURL: URL? = nil,
        sessionToken: String? = nil
    ) {
        self.router = router
        let baseDir = Self.defaultBaseDirectory()
        self.socketURL = socketURL ?? baseDir.appendingPathComponent("ipc.sock")
        self.tokenURL = tokenURL ?? baseDir.appendingPathComponent("ipc.token")
        self.sessionToken = sessionToken ?? Self.generateSessionToken()
    }

    public var currentSessionToken: String { sessionToken }

    public static func defaultBaseDirectory() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return appSupport.appendingPathComponent("DroidLink", isDirectory: true)
    }

    public func attach(router: DroidLinkTransportRouter) {
        self.router = router
    }

    public func start() {
        #if canImport(Darwin)
        guard !isListening else { return }
        let parent = socketURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(
            at: parent,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: parent.path)

        // Write per-session token with strict 0600 permissions.
        if let tokenData = (sessionToken + "\n").data(using: .utf8) {
            try? tokenData.write(to: tokenURL, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tokenURL.path)
        }

        let path = socketURL.path
        unlink(path)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            lastIpcStatusMessage = "Failed to open ipc.sock"
            return
        }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let maxPathLen = MemoryLayout.size(ofValue: addr.sun_path)
        let pathBytes = Array(path.utf8)
        guard pathBytes.count < maxPathLen else {
            close(fd)
            lastIpcStatusMessage = "ipc.sock path too long"
            return
        }
        withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: maxPathLen) { cPtr in
                for idx in 0..<pathBytes.count {
                    cPtr[idx] = CChar(bitPattern: pathBytes[idx])
                }
                cPtr[pathBytes.count] = 0
            }
        }

        let bindRes = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindRes == 0 else {
            close(fd)
            lastIpcStatusMessage = "Failed to bind ipc.sock (errno=\(errno))"
            return
        }

        chmod(path, 0o600)
        guard Darwin.listen(fd, 16) == 0 else {
            close(fd)
            unlink(path)
            lastIpcStatusMessage = "Failed to listen on ipc.sock"
            return
        }

        let flags = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)

        serverFd = fd
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: acceptQueue)
        source.setEventHandler { [weak self] in
            self?.acceptPendingConnections(listeningFd: fd)
        }
        source.setCancelHandler {
            close(fd)
        }
        acceptSource = source
        source.resume()

        isListening = true
        lastIpcStatusMessage = "Local IPC listening on ipc.sock (0600 + session token)"
        #endif
    }

    public func stop() {
        #if canImport(Darwin)
        guard isListening || serverFd >= 0 else { return }
        acceptSource?.cancel()
        acceptSource = nil
        serverFd = -1
        unlink(socketURL.path)
        try? FileManager.default.removeItem(at: tokenURL)
        isListening = false
        lastIpcStatusMessage = "Local IPC stopped"
        #endif
    }

    public func handle(envelope: RawWireEnvelope) async {
        guard envelope.type == .singleAppMirrorStatus,
              let status = try? envelope.decodePayload(SingleAppMirrorStatusPayload.self) else {
            return
        }
        activeSingleAppMirror = status.active ? status : nil
        lastIpcStatusMessage = status.active
            ? "Single-App Mirror active: \(status.packageName)"
            : (status.errorMessage ?? "Single-App Mirror stopped for \(status.packageName)")
    }

    /// Sends a validated `single_app_mirror_launch` payload over mTLS to Android.
    @discardableResult
    public func sendSingleAppMirrorLaunch(
        packageName: String,
        toDeviceId deviceId: String? = nil,
        fps: Int = 60,
        bitrateBps: Int = 8_000_000
    ) -> Bool {
        guard LocalIpcAllowlistValidator.isValidAndroidPackageName(packageName),
              let router else {
            return false
        }
        let payload = SingleAppMirrorLaunchPayload(
            packageName: packageName,
            fps: max(30, min(120, fps)),
            bitrateBps: max(2_000_000, min(25_000_000, bitrateBps)),
            streamPort: Int(DroidLinkPorts.mirrorStreamPort)
        )
        Task {
            try? await router.send(type: .singleAppMirrorLaunch, payload: payload, toDeviceId: deviceId)
        }
        lastIpcStatusMessage = "Launching Single-App Mirror for \(packageName)…"
        return true
    }

    /// Live unified search powering BOTH the `Cmd+K` Command Palette and Local IPC routes.
    public func liveSearchItems(query: String) -> [CommandPaletteItem] {
        var results: [CommandPaletteItem] = [
            CommandPaletteItem(id: "act.mirror", category: .quickAction, title: "Toggle Zero-ADB Screen Mirror", subtitle: "mTLS H.264 mirror stream", sfSymbol: "iphone.and.arrow.forward", badge: "Mirror"),
            CommandPaletteItem(id: "act.blackout", category: .quickAction, title: "Toggle Privacy Blackout Shield", subtitle: "Blank phone screen for banking/passwords", sfSymbol: "eye.slash.fill", badge: "Privacy"),
            CommandPaletteItem(id: "act.send_files", category: .quickAction, title: "Send Files or .apk Installer…", subtitle: "6-stream parallel SHA-256 transfer", sfSymbol: "arrow.up.doc.fill", badge: "Transfer"),
            CommandPaletteItem(id: "act.hotspot", category: .quickAction, title: "Toggle Instant Hotspot Bridge", subtitle: "Direct local Wi-Fi handoff", sfSymbol: "personalhotspot", badge: "Network"),
            CommandPaletteItem(id: "act.find_phone", category: .quickAction, title: "Ring / Find My Phone", subtitle: "Override silent mode & flash torch", sfSymbol: "bell.and.waves.left.and.right.fill", badge: "Alert"),
            CommandPaletteItem(id: "act.scan_doc", category: .quickAction, title: "Scan Document from Phone", subtitle: "CameraX multi-page PDF handoff", sfSymbol: "doc.viewfinder", badge: "Scan"),
            CommandPaletteItem(id: "act.lock_mac", category: .quickAction, title: "Lock Mac Screen Now", subtitle: "Immediate native screen lock", sfSymbol: "lock.fill", badge: "Lock"),
            CommandPaletteItem(id: "act.export_diag", category: .quickAction, title: "Export Redacted Diagnostic Bundle", subtitle: "Privacy-safe JSON bundle to ~/Downloads", sfSymbol: "doc.badge.gearshape", badge: "Health"),
            CommandPaletteItem(id: "act.nav_overview", category: .quickAction, title: "Go to Overview", subtitle: "Bento Dashboard & live RTT", sfSymbol: "square.grid.2x2.fill", badge: "⌘1"),
            CommandPaletteItem(id: "act.nav_files", category: .quickAction, title: "Go to Files & Sync", subtitle: "Parallel transfers, Delta Sync & Camera Roll", sfSymbol: "folder.badge.gearshape", badge: "⌘2"),
            CommandPaletteItem(id: "act.nav_mirror", category: .quickAction, title: "Go to Mirror & AV", subtitle: "Webcam, Virtual Mic, Reverse Audio, OCR", sfSymbol: "iphone.gen3.radiowaves.left.and.right", badge: "⌘3"),
            CommandPaletteItem(id: "act.nav_input", category: .quickAction, title: "Go to Input & Control", subtitle: "Trackpad, Macro Deck & Universal Control", sfSymbol: "hand.point.up.left.and.text.fill", badge: "⌘4"),
            CommandPaletteItem(id: "act.nav_security", category: .quickAction, title: "Go to Security & Health", subtitle: "Permissions, Audit Log & Offline License", sfSymbol: "checkmark.shield.fill", badge: "⌘5")
        ]

        let cleanQuery = LocalIpcAllowlistValidator.sanitizeQuery(query)
        if let provider = serviceProvider {
            for contact in provider.searchContacts(query: cleanQuery).prefix(12) {
                results.append(CommandPaletteItem(
                    id: "contact.call.\(contact.phoneNumber)",
                    category: .contact,
                    title: "Call \(contact.name)",
                    subtitle: "\(contact.phoneNumber) · Place call via paired Android",
                    sfSymbol: "phone.fill",
                    badge: "Call"
                ))
                results.append(CommandPaletteItem(
                    id: "contact.sms.\(contact.phoneNumber)",
                    category: .contact,
                    title: "SMS \(contact.name)",
                    subtitle: contact.snippet?.isEmpty == false ? contact.snippet! : contact.phoneNumber,
                    sfSymbol: "message.fill",
                    badge: "SMS"
                ))
            }
            for clip in provider.recentClipboardItems(limit: 10) {
                results.append(CommandPaletteItem(
                    id: "clip.\(clip.entryId)",
                    category: .clipboard,
                    title: String(clip.preview.prefix(64)),
                    subtitle: "Copy & push to Universal Clipboard",
                    sfSymbol: "doc.on.clipboard",
                    badge: "Copy"
                ))
            }
            for app in provider.installedAndroidApps(query: cleanQuery.isEmpty ? nil : cleanQuery).prefix(16) {
                results.append(CommandPaletteItem(
                    id: "app.\(app.packageName)",
                    category: .app,
                    title: app.appName,
                    subtitle: "\(app.packageName) · Launch Single-App Mirror",
                    sfSymbol: "app.fill",
                    badge: "Mirror"
                ))
            }
        }

        let lowered = cleanQuery.lowercased()
        guard !lowered.isEmpty else { return results }
        return results.filter {
            $0.title.lowercased().contains(lowered)
                || $0.subtitle.lowercased().contains(lowered)
                || $0.category.rawValue.lowercased().contains(lowered)
        }
    }

    /// Processes a single IPC request after validating session token, command allowlist, and parameters.
    public func processRequest(_ request: LocalIpcRequest) -> LocalIpcResponse {
        let tokenValid = DroidLinkCrypto.constantTimeEqual(
            Data(request.token.utf8),
            Data(sessionToken.utf8)
        )
        guard tokenValid else {
            return LocalIpcResponse(ok: false, command: request.command, message: "Unauthorized IPC session token")
        }

        guard let cmd = LocalIpcCommand(rawValue: request.command.lowercased()) else {
            return LocalIpcResponse(ok: false, command: request.command, message: "Unsupported IPC command '\(request.command)'")
        }

        guard let provider = serviceProvider else {
            return LocalIpcResponse(ok: false, command: cmd.rawValue, message: "DroidLink service provider unavailable")
        }

        switch cmd {
        case .status:
            let snap = provider.currentStatusSnapshot()
            let summary = snap.connected
                ? "Connected to \(snap.peerName ?? "Android") via \(snap.transport)"
                : "Disconnected"
            return LocalIpcResponse(ok: true, command: cmd.rawValue, message: summary, status: snap)

        case .contacts:
            let q = LocalIpcAllowlistValidator.sanitizeQuery(request.query ?? "")
            let list = provider.searchContacts(query: q)
            return LocalIpcResponse(
                ok: true,
                command: cmd.rawValue,
                message: "Found \(list.count) contact(s)",
                contacts: list
            )

        case .clipboard:
            let items = provider.recentClipboardItems(limit: 20)
            return LocalIpcResponse(
                ok: true,
                command: cmd.rawValue,
                message: "Returned \(items.count) clipboard item(s)",
                clipboard: items
            )

        case .apps:
            let q = request.query.map { LocalIpcAllowlistValidator.sanitizeQuery($0) }
            let apps = provider.installedAndroidApps(query: q?.isEmpty == true ? nil : q)
            return LocalIpcResponse(
                ok: true,
                command: cmd.rawValue,
                message: "Found \(apps.count) installed Android app(s)",
                apps: apps
            )

        case .call:
            guard let num = request.number, LocalIpcAllowlistValidator.isValidPhoneNumber(num) else {
                return LocalIpcResponse(ok: false, command: cmd.rawValue, message: "Invalid phone number")
            }
            let ok = provider.placeCall(phoneNumber: num)
            return LocalIpcResponse(
                ok: ok,
                command: cmd.rawValue,
                message: ok ? "Dialing \(num) on paired Android" : "Unable to dial \(num)"
            )

        case .sms:
            guard let num = request.number, LocalIpcAllowlistValidator.isValidPhoneNumber(num) else {
                return LocalIpcResponse(ok: false, command: cmd.rawValue, message: "Invalid phone number")
            }
            let body = (request.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty, body.count <= 1600 else {
                return LocalIpcResponse(ok: false, command: cmd.rawValue, message: "SMS text must be 1–1600 characters")
            }
            let ok = provider.sendSms(phoneNumber: num, body: body)
            return LocalIpcResponse(
                ok: ok,
                command: cmd.rawValue,
                message: ok ? "Queued SMS to \(num)" : "Unable to send SMS to \(num)"
            )

        case .send:
            guard let rawPath = request.filePath,
                  let fileURL = LocalIpcAllowlistValidator.validateLocalFileURL(rawPath, requireExists: true) else {
                return LocalIpcResponse(ok: false, command: cmd.rawValue, message: "File does not exist or path is invalid")
            }
            let ok = provider.sendLocalFile(url: fileURL)
            return LocalIpcResponse(
                ok: ok,
                command: cmd.rawValue,
                message: ok ? "Sending \(fileURL.lastPathComponent) over mTLS" : "Unable to send \(fileURL.lastPathComponent)"
            )

        case .mirror:
            if let pkg = request.appPackage, !pkg.isEmpty {
                guard LocalIpcAllowlistValidator.isValidAndroidPackageName(pkg) else {
                    return LocalIpcResponse(ok: false, command: cmd.rawValue, message: "Invalid Android package name '\(pkg)'")
                }
                let ok = provider.launchMirror(appPackage: pkg)
                return LocalIpcResponse(
                    ok: ok,
                    command: cmd.rawValue,
                    message: ok ? "Launching Single-App Mirror for \(pkg)" : "Unable to launch Single-App Mirror"
                )
            }
            let ok = provider.launchMirror(appPackage: nil)
            return LocalIpcResponse(
                ok: ok,
                command: cmd.rawValue,
                message: ok ? "Zero-ADB Screen Mirror requested" : "Unable to start Screen Mirror"
            )

        case .action:
            guard let rawName = request.actionName,
                  let action = LocalIpcAllowlistValidator.validateQuickAction(rawName) else {
                return LocalIpcResponse(
                    ok: false,
                    command: cmd.rawValue,
                    message: "Unknown action. Allowed: \(LocalIpcQuickAction.allCases.map(\.rawValue).joined(separator: ", "))"
                )
            }
            let resultMsg = provider.performQuickAction(action)
            return LocalIpcResponse(ok: true, command: cmd.rawValue, message: resultMsg)
        }
    }

    private static func generateSessionToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        #if canImport(Security)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if status != errSecSuccess {
            for idx in bytes.indices { bytes[idx] = UInt8.random(in: 0...255) }
        }
        #else
        for idx in bytes.indices { bytes[idx] = UInt8.random(in: 0...255) }
        #endif
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    #if canImport(Darwin)
    private nonisolated func acceptPendingConnections(listeningFd: Int32) {
        while true {
            var clientAddr = sockaddr_un()
            var clientLen = socklen_t(MemoryLayout<sockaddr_un>.size)
            let clientFd = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    Darwin.accept(listeningFd, sockPtr, &clientLen)
                }
            }
            if clientFd < 0 {
                if errno == EAGAIN || errno == EWOULDBLOCK { break }
                break
            }

            let peer = UnixSocketPeerAuthenticator.verifySameUser(fileDescriptor: clientFd)
            guard peer.allowed else {
                Self.writeJSONLine(
                    LocalIpcResponse(ok: false, command: "auth", message: "Unauthorized local socket caller UID"),
                    to: clientFd
                )
                close(clientFd)
                continue
            }

            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                self?.handleClientConnection(clientFd: clientFd)
            }
        }
    }

    private nonisolated func handleClientConnection(clientFd: Int32) {
        defer { close(clientFd) }
        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(clientFd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(clientFd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        guard let lineData = Self.readLine(from: clientFd, maxBytes: 65_536),
              let request = try? JSONDecoder().decode(LocalIpcRequest.self, from: lineData) else {
            Self.writeJSONLine(
                LocalIpcResponse(ok: false, command: "parse", message: "Invalid ipc.sock JSON payload"),
                to: clientFd
            )
            return
        }

        let semaphore = DispatchSemaphore(value: 0)
        let box = IpcResponseBox(LocalIpcResponse(ok: false, command: request.command, message: "Bridge unavailable"))
        Task { @MainActor [weak self] in
            if let self {
                box.set(self.processRequest(request))
            }
            semaphore.signal()
        }
        _ = semaphore.wait(timeout: .now() + 5.0)
        Self.writeJSONLine(box.get(), to: clientFd)
    }

    private nonisolated static func readLine(from fd: Int32, maxBytes: Int) -> Data? {
        var data = Data()
        var buf = [UInt8](repeating: 0, count: 2048)
        while data.count < maxBytes {
            let n = Darwin.read(fd, &buf, min(buf.count, maxBytes - data.count))
            if n <= 0 { break }
            data.append(contentsOf: buf[0..<n])
            if let nl = data.firstIndex(of: 0x0A) {
                return data.subdata(in: 0..<nl)
            }
        }
        return data.isEmpty ? nil : data
    }

    private nonisolated static func writeJSONLine<T: Encodable>(_ value: T, to fd: Int32) {
        guard var data = try? JSONEncoder().encode(value) else { return }
        data.append(0x0A)
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var remaining = raw.count
            var offset = 0
            while remaining > 0 {
                let written = Darwin.write(fd, base.advanced(by: offset), remaining)
                if written <= 0 { break }
                remaining -= written
                offset += written
            }
        }
    }
    #endif
}

private final class IpcResponseBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: LocalIpcResponse
    init(_ value: LocalIpcResponse) { self.value = value }
    func set(_ next: LocalIpcResponse) { lock.lock(); value = next; lock.unlock() }
    func get() -> LocalIpcResponse { lock.lock(); defer { lock.unlock() }; return value }
}
