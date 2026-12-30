import AppKit
import CryptoKit
import DroidLinkCore
import Foundation
import Network
import Security
import SwiftUI
import CoreImage.CIFilterBuiltins

public struct SharedWebFileItem: Codable, Identifiable, Equatable, Sendable {
    public var id: String { name }
    public let name: String
    public let sizeBytes: Int64
    public let path: String
}

/// Zero-dependency local HTTP/1.1 + RFC 6455 WebSocket server on port 47980 enabling any iPhone
/// (or browser on LAN) to securely stream large files, sync clipboard & Quick Notes, and view live status.
/// - Per-session cryptographic token + 6-digit PIN authentication on all `/api/*` and `/ws` endpoints
/// - Streaming disk I/O (`FileHandle`) for uploads and downloads (zero full-file RAM buffering)
/// - Proper `JSONEncoder` serialization across all JSON responses
@MainActor
public final class LocalWebCompanionServer: ObservableObject {
    @Published public private(set) var isRunning: Bool = false
    @Published public private(set) var companionURLString: String = ""
    @Published public private(set) var qrURLString: String = ""
    @Published public private(set) var sessionPin: String = ""
    @Published public private(set) var qrImage: NSImage?
    @Published public private(set) var sharedFiles: [SharedWebFileItem] = []
    @Published public private(set) var receivedFromIPhoneCount: Int = 0
    @Published public private(set) var connectedWebSocketClients: Int = 0
    @Published public private(set) var guestDropStatus: GuestDropPublicStatus = GuestDropPublicStatus(
        active: false,
        remainingSeconds: 0,
        expiresAtEpochMs: nil,
        maxUploadBytes: GuestDropSessionManager.defaultMaxUploadBytes,
        uploadedFileCount: 0
    )
    @Published public private(set) var activeGuestDropPin: String?

    nonisolated public static let webPort: UInt16 = 47980
    nonisolated private static let maxHeaderBytes = 64 * 1024
    nonisolated private static let maxApiJsonBodyBytes = 2 * 1024 * 1024
    nonisolated private static let streamChunkSize = 65_536

    public let guestDrop: GuestDropSessionManager

    private let macName: String
    private let downloadsDir: URL
    private let sharedDir: URL
    private let guestDropDir: URL
    private weak var clipboardModule: ClipboardHistoryModule?
    private weak var fileSyncModule: FileAndFolderSyncModule?
    private weak var quickNotesModule: QuickNotesModule?
    private weak var mediaModule: MediaAndRemoteModule?
    private var androidDevicesProvider: (() -> [String])?
    private var listener: NWListener?
    private let serverQueue = DispatchQueue(label: "com.droidlink.macos.webcompanion", qos: .userInitiated)
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private let cachedHtml: Data

    private let authLock = NSLock()
    private nonisolated(unsafe) var sessionToken: String = ""
    private nonisolated(unsafe) var currentPin: String = ""

    private let wsLock = NSLock()
    private nonisolated(unsafe) var webSocketClients: [ObjectIdentifier: NWConnection] = [:]

    public init(
        macName: String = Host.current().localizedName ?? "Mac",
        clipboardModule: ClipboardHistoryModule? = nil,
        fileSyncModule: FileAndFolderSyncModule? = nil,
        quickNotesModule: QuickNotesModule? = nil,
        mediaModule: MediaAndRemoteModule? = nil,
        guestDropManager: GuestDropSessionManager? = nil,
        androidDevicesProvider: (() -> [String])? = nil
    ) {
        self.macName = macName
        self.clipboardModule = clipboardModule
        self.fileSyncModule = fileSyncModule
        self.quickNotesModule = quickNotesModule
        self.mediaModule = mediaModule
        self.guestDrop = guestDropManager ?? GuestDropSessionManager()
        self.androidDevicesProvider = androidDevicesProvider

        let home = FileManager.default.homeDirectoryForCurrentUser
        self.downloadsDir = home.appendingPathComponent("Downloads/DroidLink/iPhone", isDirectory: true)
        self.sharedDir = home.appendingPathComponent("Downloads/DroidLink/SharedForIPhone", isDirectory: true)
        self.guestDropDir = home.appendingPathComponent("Downloads/DroidLink/GuestDrop", isDirectory: true)
        try? FileManager.default.createDirectory(at: downloadsDir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: sharedDir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: guestDropDir, withIntermediateDirectories: true)

        self.cachedHtml = Self.loadCompanionHtml()
        self.guestDropStatus = self.guestDrop.publicStatus()
        self.guestDrop.onSessionChanged = { [weak self] status in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.guestDropStatus = status
                self.activeGuestDropPin = status.active ? self.guestDrop.currentHostSession()?.pin : nil
                self.broadcastLiveStatus(event: "guest_drop_updated")
            }
        }
        rotateSessionCredentials(refreshQr: false)
        refreshSharedFilesList()
    }

    @discardableResult
    public func startGuestDropSession() -> GuestDropHostSession {
        let session = guestDrop.startSession()
        guestDropStatus = guestDrop.publicStatus()
        activeGuestDropPin = session.pin
        return session
    }

    public func revokeGuestDropSession() {
        guestDrop.revokeSession()
        guestDropStatus = guestDrop.publicStatus()
        activeGuestDropPin = nil
    }

    public func attachQuickNotes(_ module: QuickNotesModule) {
        self.quickNotesModule = module
    }

    public func start() {
        guard listener == nil else { return }
        guard let port = NWEndpoint.Port(rawValue: Self.webPort) else { return }

        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            let listener = try NWListener(using: params, on: port)
            listener.newConnectionHandler = { [weak self] conn in
                self?.handleClientConnection(conn)
            }
            listener.start(queue: serverQueue)
            self.listener = listener
            isRunning = true
            refreshEndpointAndQR()
        } catch {
            NSLog("[DroidLink][WebCompanion] Failed to start on port \(Self.webPort): \(error.localizedDescription)")
        }
    }

    public func stop() {
        listener?.cancel()
        listener = nil
        closeAllWebSockets()
        isRunning = false
    }

    public func rotateSessionCredentials(refreshQr: Bool = true) {
        let token = Self.generateRandomHex(byteCount: 24)
        let pin = Self.generateSixDigitPin()
        authLock.lock()
        sessionToken = token
        currentPin = pin
        authLock.unlock()
        sessionPin = pin
        closeAllWebSockets()
        if refreshQr {
            refreshEndpointAndQR()
        }
    }

    public func refreshEndpointAndQR() {
        let ip = QRPairingController.discoverLocalIPv4Addresses().first ?? "127.0.0.1"
        let baseUrl = "http://\(ip):\(Self.webPort)"
        let token = activeSessionToken()
        let authedUrl = "\(baseUrl)/?token=\(token)"
        companionURLString = baseUrl
        qrURLString = authedUrl
        qrImage = generateQR(for: authedUrl)
    }

    public func addFilesToShareWithIPhone(_ urls: [URL]) {
        for url in urls {
            let safeName = Self.sanitizeFileName(url.lastPathComponent)
            let dest = sharedDir.appendingPathComponent(safeName)
            try? FileManager.default.removeItem(at: dest)
            try? FileManager.default.copyItem(at: url, to: dest)
        }
        refreshSharedFilesList()
        broadcastLiveStatus(event: "files_updated")
    }

    public func removeSharedFile(_ item: SharedWebFileItem) {
        try? FileManager.default.removeItem(atPath: item.path)
        refreshSharedFilesList()
        broadcastLiveStatus(event: "files_updated")
    }

    public func refreshSharedFilesList() {
        let items = (try? FileManager.default.contentsOfDirectory(
            at: sharedDir,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        )) ?? []

        sharedFiles = items.compactMap { url in
            guard let vals = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
                  vals.isRegularFile == true else { return nil }
            return SharedWebFileItem(
                name: url.lastPathComponent,
                sizeBytes: Int64(vals.fileSize ?? 0),
                path: url.path
            )
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    public func broadcastLiveStatus(event: String = "status_update") {
        struct LiveWsEvent: Codable {
            let type: String
            let version: String
            let macName: String
            let androidDevices: [String]
            let receivedCount: Int
            let sharedFileCount: Int
            let notesCount: Int
            let timestampMs: Int64
        }

        let payload = LiveWsEvent(
            type: event,
            version: DroidLinkAppMetadata.appVersion,
            macName: macName,
            androidDevices: androidDevicesProvider?() ?? [],
            receivedCount: receivedFromIPhoneCount,
            sharedFileCount: sharedFiles.count,
            notesCount: quickNotesModule?.notes.filter { !$0.isDeleted }.count ?? 0,
            timestampMs: Int64(Date().timeIntervalSince1970 * 1000)
        )
        guard let json = try? JSONEncoder().encode(payload) else { return }
        let frame = Self.makeWebSocketTextFrame(json)

        wsLock.lock()
        let clients = Array(webSocketClients.values)
        wsLock.unlock()

        for client in clients {
            client.send(content: frame, completion: .contentProcessed { _ in })
        }
    }

    // MARK: - Auth Helpers

    private nonisolated func activeSessionToken() -> String {
        authLock.lock()
        defer { authLock.unlock() }
        return sessionToken
    }

    private nonisolated func activeSessionPin() -> String {
        authLock.lock()
        defer { authLock.unlock() }
        return currentPin
    }

    private nonisolated func isAuthorized(headers: [String: String], queryParams: [String: String]) -> Bool {
        let expected = activeSessionToken()
        guard !expected.isEmpty else { return false }

        var supplied = headers["x-droidlink-token"]
        if supplied == nil, let auth = headers["authorization"], auth.lowercased().hasPrefix("bearer ") {
            supplied = String(auth.dropFirst(7)).trimmingCharacters(in: .whitespaces)
        }
        if supplied == nil {
            supplied = queryParams["token"]
        }
        guard let candidate = supplied, !candidate.isEmpty else { return false }
        return DroidLinkCrypto.constantTimeEqual(Data(candidate.utf8), Data(expected.utf8))
    }

    private nonisolated func verifyPin(_ pin: String) -> Bool {
        let expected = activeSessionPin()
        guard !expected.isEmpty else { return false }
        return DroidLinkCrypto.constantTimeEqual(Data(pin.trimmingCharacters(in: .whitespacesAndNewlines).utf8), Data(expected.utf8))
    }

    // MARK: - Streaming HTTP/1.1 & WebSocket Connection Handler

    private nonisolated func handleClientConnection(_ connection: NWConnection) {
        connection.start(queue: serverQueue)
        readHttpHeaders(on: connection, buffer: Data())
    }

    private nonisolated func readHttpHeaders(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: Self.streamChunkSize) { [weak self] chunk, _, isComplete, error in
            guard let self else {
                connection.cancel()
                return
            }
            var acc = buffer
            if let chunk { acc.append(chunk) }

            if let range = acc.range(of: Data("\r\n\r\n".utf8)) {
                let headerData = Data(acc[..<range.lowerBound])
                let initialBody = acc.count > range.upperBound ? Data(acc[range.upperBound...]) : Data()
                self.dispatchParsedHeaders(headerData: headerData, initialBody: initialBody, connection: connection)
                return
            }

            if acc.count > Self.maxHeaderBytes {
                self.sendJsonError(connection: connection, status: "431 Request Header Fields Too Large", message: "Request headers too large")
                return
            }

            if isComplete || error != nil {
                connection.cancel()
                return
            }

            self.readHttpHeaders(on: connection, buffer: acc)
        }
    }

    private nonisolated func dispatchParsedHeaders(headerData: Data, initialBody: Data, connection: NWConnection) {
        let headerStr = String(data: headerData, encoding: .utf8) ?? ""
        let lines = headerStr.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else {
            sendJsonError(connection: connection, status: "400 Bad Request", message: "Malformed HTTP request")
            return
        }

        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else {
            sendJsonError(connection: connection, status: "400 Bad Request", message: "Malformed HTTP request line")
            return
        }

        let method = String(parts[0]).uppercased()
        let rawTarget = String(parts[1])
        let targetParts = rawTarget.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let rawPath = String(targetParts[0])
        let queryParams = targetParts.count > 1 ? Self.parseQueryParams(String(targetParts[1])) : [:]

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            if let colon = line.firstIndex(of: ":") {
                let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let val = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                headers[key] = val
            }
        }

        // WebSocket upgrade for live status (/ws?token=...)
        if method == "GET" && rawPath == "/ws" && headers["upgrade"]?.lowercased() == "websocket" {
            guard isAuthorized(headers: headers, queryParams: queryParams) else {
                sendJsonError(connection: connection, status: "401 Unauthorized", message: "Valid session token required")
                return
            }
            guard let wsKey = headers["sec-websocket-key"], !wsKey.isEmpty else {
                sendJsonError(connection: connection, status: "400 Bad Request", message: "Missing Sec-WebSocket-Key")
                return
            }
            upgradeToWebSocket(connection: connection, clientKey: wsKey)
            return
        }

        // Streaming upload directly to disk (POST /api/upload or POST /api/files/upload)
        if method == "POST" && (rawPath == "/api/upload" || rawPath == "/api/files/upload") {
            guard isAuthorized(headers: headers, queryParams: queryParams) else {
                sendJsonError(connection: connection, status: "401 Unauthorized", message: "Session PIN or QR token required")
                return
            }
            let contentLength = Int64(headers["content-length"] ?? "") ?? -1
            guard contentLength >= 0 else {
                sendJsonError(connection: connection, status: "411 Length Required", message: "Content-Length header is required")
                return
            }
            handleStreamingUpload(
                headers: headers,
                contentLength: contentLength,
                initialBody: initialBody,
                connection: connection
            )
            return
        }

        // [FEAT-21] Guest Drop streaming upload (POST /api/guest/upload) with strict size & path-traversal guards
        if method == "POST" && rawPath == "/api/guest/upload" {
            let token = Self.extractBearerOrQueryToken(headers: headers, queryParams: queryParams)
            guard guestDrop.isValidGuestToken(token) else {
                sendJsonError(connection: connection, status: "401 Unauthorized", message: "Valid Guest Drop session token required")
                return
            }
            let contentLength = Int64(headers["content-length"] ?? "") ?? -1
            guard contentLength >= 0 else {
                sendJsonError(connection: connection, status: "411 Length Required", message: "Content-Length header is required")
                return
            }
            let rawName = (headers["x-file-name"] ?? queryParams["name"] ?? "guest_upload.bin")
                .removingPercentEncoding ?? "guest_upload.bin"
            switch guestDrop.validateGuestUpload(
                requestedFilename: rawName,
                contentLength: contentLength,
                rootDirectory: guestDropDir
            ) {
            case .rejected(let code, let reason):
                let statusStr = code == 413 ? "413 Payload Too Large" : (code == 403 ? "403 Forbidden" : "400 Bad Request")
                sendJsonError(connection: connection, status: statusStr, message: reason)
                return
            case .allowed(let destURL, let safeName):
                handleConfinedStreamingUpload(
                    destURL: destURL,
                    safeName: safeName,
                    contentLength: contentLength,
                    initialBody: initialBody,
                    connection: connection,
                    isGuestDrop: true
                )
                return
            }
        }

        // Small JSON / static HTTP routes
        let contentLength = Int(headers["content-length"] ?? "") ?? 0
        if contentLength > Self.maxApiJsonBodyBytes {
            sendJsonError(connection: connection, status: "413 Payload Too Large", message: "Request body exceeds limit")
            return
        }

        readRemainingSmallBody(
            on: connection,
            accumulated: initialBody,
            expectedLength: contentLength
        ) { [weak self] bodyData in
            guard let self else {
                connection.cancel()
                return
            }
            Task { @MainActor in
                await self.routeSmallHttpRequest(
                    method: method,
                    rawPath: rawPath,
                    queryParams: queryParams,
                    headers: headers,
                    bodyData: bodyData,
                    connection: connection
                )
            }
        }
    }

    private nonisolated func readRemainingSmallBody(
        on connection: NWConnection,
        accumulated: Data,
        expectedLength: Int,
        completion: @escaping @Sendable (Data) -> Void
    ) {
        if accumulated.count >= expectedLength {
            completion(Data(accumulated.prefix(expectedLength)))
            return
        }
        let remaining = expectedLength - accumulated.count
        connection.receive(minimumIncompleteLength: 1, maximumLength: min(remaining, Self.streamChunkSize)) { [weak self] chunk, _, isComplete, error in
            guard let self else {
                connection.cancel()
                return
            }
            var acc = accumulated
            if let chunk { acc.append(chunk) }
            if acc.count >= expectedLength || isComplete || error != nil {
                completion(Data(acc.prefix(expectedLength)))
                return
            }
            self.readRemainingSmallBody(on: connection, accumulated: acc, expectedLength: expectedLength, completion: completion)
        }
    }

    // MARK: - Chunked Disk Streaming Upload (No RAM Buffering)

    private nonisolated func handleStreamingUpload(
        headers: [String: String],
        contentLength: Int64,
        initialBody: Data,
        connection: NWConnection
    ) {
        let encodedName = headers["x-file-name"] ?? "Upload_\(Int(Date().timeIntervalSince1970)).bin"
        let decodedName = encodedName.removingPercentEncoding ?? encodedName
        let safeName = Self.sanitizeFileName(decodedName)
        let destURL = Self.uniqueDestinationURL(in: downloadsDir, fileName: safeName)
        let forwardAndroid = headers["x-forward-android"] == "1"

        FileManager.default.createFile(atPath: destURL.path, contents: nil)
        guard let fileHandle = try? FileHandle(forWritingTo: destURL) else {
            sendJsonError(connection: connection, status: "500 Internal Server Error", message: "Could not create destination file")
            return
        }

        var written: Int64 = 0
        if !initialBody.isEmpty {
            let sliceLen = Int(min(Int64(initialBody.count), contentLength))
            let firstSlice = initialBody.prefix(sliceLen)
            do {
                try fileHandle.write(contentsOf: firstSlice)
                written += Int64(firstSlice.count)
            } catch {
                try? fileHandle.close()
                try? FileManager.default.removeItem(at: destURL)
                sendJsonError(connection: connection, status: "500 Internal Server Error", message: error.localizedDescription)
                return
            }
        }

        streamUploadChunk(
            connection: connection,
            fileHandle: fileHandle,
            destURL: destURL,
            safeName: destURL.lastPathComponent,
            forwardAndroid: forwardAndroid,
            writtenSoFar: written,
            totalExpected: contentLength
        )
    }

    private nonisolated func streamUploadChunk(
        connection: NWConnection,
        fileHandle: FileHandle,
        destURL: URL,
        safeName: String,
        forwardAndroid: Bool,
        writtenSoFar: Int64,
        totalExpected: Int64,
        isGuestDrop: Bool = false
    ) {
        if writtenSoFar >= totalExpected {
            try? fileHandle.close()
            if isGuestDrop {
                guestDrop.recordCompletedUpload()
            }
            struct UploadResponse: Codable {
                let ok: Bool
                let fileName: String
                let bytesWritten: Int64
            }
            let response = UploadResponse(ok: true, fileName: safeName, bytesWritten: writtenSoFar)
            let json = (try? JSONEncoder().encode(response)) ?? Data("{\"ok\":true}".utf8)
            sendHttp(connection: connection, status: "200 OK", contentType: "application/json", body: json)

            Task { @MainActor in
                if isGuestDrop {
                    self.guestDropStatus = self.guestDrop.publicStatus()
                } else {
                    self.receivedFromIPhoneCount += 1
                    if forwardAndroid, let firstAndroid = self.androidDevicesProvider?().first {
                        self.fileSyncModule?.sendFiles([destURL], toDeviceId: firstAndroid)
                    }
                }
                self.broadcastLiveStatus(event: isGuestDrop ? "guest_upload_complete" : "upload_complete")
            }
            return
        }

        let remaining = totalExpected - writtenSoFar
        let toRead = Int(min(Int64(Self.streamChunkSize), remaining))
        connection.receive(minimumIncompleteLength: 1, maximumLength: toRead) { [weak self] chunk, _, isComplete, error in
            guard let self else {
                try? fileHandle.close()
                connection.cancel()
                return
            }
            if let error {
                try? fileHandle.close()
                try? FileManager.default.removeItem(at: destURL)
                self.sendJsonError(connection: connection, status: "400 Bad Request", message: "Upload interrupted: \(error.localizedDescription)")
                return
            }
            var nextWritten = writtenSoFar
            if let chunk, !chunk.isEmpty {
                let sliceLen = Int(min(Int64(chunk.count), totalExpected - nextWritten))
                do {
                    try fileHandle.write(contentsOf: chunk.prefix(sliceLen))
                    nextWritten += Int64(sliceLen)
                } catch {
                    try? fileHandle.close()
                    try? FileManager.default.removeItem(at: destURL)
                    self.sendJsonError(connection: connection, status: "500 Internal Server Error", message: error.localizedDescription)
                    return
                }
            }
            if isComplete && nextWritten < totalExpected {
                try? fileHandle.close()
                try? FileManager.default.removeItem(at: destURL)
                self.sendJsonError(connection: connection, status: "400 Bad Request", message: "Incomplete file upload")
                return
            }
            self.streamUploadChunk(
                connection: connection,
                fileHandle: fileHandle,
                destURL: destURL,
                safeName: safeName,
                forwardAndroid: forwardAndroid,
                writtenSoFar: nextWritten,
                totalExpected: totalExpected,
                isGuestDrop: isGuestDrop
            )
        }
    }

    // MARK: - Authenticated JSON / Static Routes

    private func routeSmallHttpRequest(
        method: String,
        rawPath: String,
        queryParams: [String: String],
        headers: [String: String],
        bodyData: Data,
        connection: NWConnection
    ) async {
        // Static Web Companion HTML (Host + 10-Min Guest Drop routes)
        if method == "GET" && (rawPath == "/" || rawPath == "/index.html" || rawPath == "/guest" || rawPath == "/guest/") {
            sendHttp(connection: connection, status: "200 OK", contentType: "text/html; charset=utf-8", body: cachedHtml)
            return
        }

        // PIN-to-Token exchange endpoint
        if method == "POST" && rawPath == "/api/auth" {
            struct PinAuthReq: Codable { let pin: String }
            struct PinAuthResp: Codable { let ok: Bool; let token: String }
            guard let req = try? JSONDecoder().decode(PinAuthReq.self, from: bodyData),
                  verifyPin(req.pin) else {
                sendJsonError(connection: connection, status: "401 Unauthorized", message: "Invalid 6-digit session PIN")
                return
            }
            let resp = PinAuthResp(ok: true, token: activeSessionToken())
            let json = (try? JSONEncoder().encode(resp)) ?? Data("{\"ok\":false}".utf8)
            sendHttp(connection: connection, status: "200 OK", contentType: "application/json", body: json)
            return
        }

        // [FEAT-21] Guest Drop Public Status (never leaks PIN or token)
        if method == "GET" && rawPath == "/api/guest/status" {
            let status = guestDrop.publicStatus()
            guestDropStatus = status
            let json = (try? JSONEncoder().encode(status)) ?? Data("{\"active\":false}".utf8)
            sendHttp(connection: connection, status: "200 OK", contentType: "application/json", body: json)
            return
        }

        // [FEAT-21] Guest Drop 4-digit PIN authentication with constant-time check & brute-force rate limit
        if method == "POST" && rawPath == "/api/guest/auth" {
            struct GuestAuthReq: Codable { let pin: String }
            struct GuestAuthResp: Codable {
                let ok: Bool
                let token: String
                let expiresAtEpochMs: Int64
                let remainingSeconds: Int
            }
            guard let req = try? JSONDecoder().decode(GuestAuthReq.self, from: bodyData) else {
                sendJsonError(connection: connection, status: "400 Bad Request", message: "Invalid JSON payload")
                return
            }
            let clientKey = Self.clientRateLimitKey(from: connection, headers: headers)
            switch guestDrop.authenticate(pin: req.pin, clientKey: clientKey) {
            case .authenticated(let token, let expiresMs, let remaining):
                let resp = GuestAuthResp(ok: true, token: token, expiresAtEpochMs: expiresMs, remainingSeconds: remaining)
                let json = (try? JSONEncoder().encode(resp)) ?? Data("{\"ok\":false}".utf8)
                sendHttp(connection: connection, status: "200 OK", contentType: "application/json", body: json)
            case .inactiveOrExpired:
                sendJsonError(connection: connection, status: "403 Forbidden", message: "Guest Drop mode is not active or has expired")
            case .invalidPin(let attemptsRemaining):
                sendJsonError(connection: connection, status: "401 Unauthorized", message: "Invalid Guest Drop PIN (\(attemptsRemaining) attempts remaining)")
            case .rateLimited(let retryAfter):
                let body = Data("{\"ok\":false,\"error\":\"Too many failed PIN attempts\",\"retryAfterSeconds\":\(retryAfter)}".utf8)
                let header = "HTTP/1.1 429 Too Many Requests\r\nContent-Type: application/json\r\nRetry-After: \(retryAfter)\r\nContent-Length: \(body.count)\r\nConnection: close\r\nCache-Control: no-store\r\n\r\n"
                var packet = Data(header.utf8)
                packet.append(body)
                connection.send(content: packet, completion: .contentProcessed { _ in connection.cancel() })
            }
            return
        }

        // [FEAT-21] Guest Drop confined file list (guest-token or host-token authorized)
        if method == "GET" && rawPath == "/api/guest/files" {
            let token = Self.extractBearerOrQueryToken(headers: headers, queryParams: queryParams)
            guard guestDrop.isValidGuestToken(token) || isAuthorized(headers: headers, queryParams: queryParams) else {
                sendJsonError(connection: connection, status: "401 Unauthorized", message: "Guest Drop token required")
                return
            }
            struct GuestFileEntry: Codable {
                let name: String
                let sizeBytes: Int64
                let source: String
            }
            struct GuestFilesResp: Codable {
                let status: GuestDropPublicStatus
                let files: [GuestFileEntry]
            }
            var entries: [GuestFileEntry] = []
            for (dir, source) in [(guestDropDir, "guest"), (sharedDir, "shared")] {
                let urls = (try? FileManager.default.contentsOfDirectory(
                    at: dir,
                    includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
                    options: [.skipsHiddenFiles]
                )) ?? []
                for url in urls {
                    let vals = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
                    guard vals?.isRegularFile == true else { continue }
                    entries.append(GuestFileEntry(name: url.lastPathComponent, sizeBytes: Int64(vals?.fileSize ?? 0), source: source))
                }
            }
            let payload = GuestFilesResp(status: guestDrop.publicStatus(), files: entries)
            let json = (try? JSONEncoder().encode(payload)) ?? Data("{\"files\":[]}".utf8)
            sendHttp(connection: connection, status: "200 OK", contentType: "application/json", body: json)
            return
        }

        // [FEAT-21] Guest Drop confined streaming download (guest-token or host-token authorized)
        if method == "GET" && rawPath.hasPrefix("/api/guest/download/") {
            let token = Self.extractBearerOrQueryToken(headers: headers, queryParams: queryParams)
            guard guestDrop.isValidGuestToken(token) || isAuthorized(headers: headers, queryParams: queryParams) else {
                sendJsonError(connection: connection, status: "401 Unauthorized", message: "Guest Drop token required")
                return
            }
            let encoded = String(rawPath.dropFirst("/api/guest/download/".count))
            let decoded = encoded.removingPercentEncoding ?? encoded
            let candidate = GuestDropSessionManager.resolveConfinedFileURL(requestedName: decoded, inside: guestDropDir)
                .flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
                ?? GuestDropSessionManager.resolveConfinedFileURL(requestedName: decoded, inside: sharedDir)
            guard let targetURL = candidate else {
                sendJsonError(connection: connection, status: "403 Forbidden", message: "Invalid or confined path rejected")
                return
            }
            streamConfinedFileDownload(from: targetURL, downloadName: targetURL.lastPathComponent, connection: connection)
            return
        }

        // All remaining /api/* endpoints require valid host session token
        guard isAuthorized(headers: headers, queryParams: queryParams) else {
            sendJsonError(connection: connection, status: "401 Unauthorized", message: "Session PIN or QR token required")
            return
        }

        if method == "GET" && rawPath == "/api/info" {
            struct InfoResponse: Codable {
                let version: String
                let macName: String
                let androidDevices: [String]
                let clipboard: [ClipboardPushPayload]
                let sharedFiles: [SharedWebFileItem]
                let notes: [QuickNoteItem]
            }
            refreshSharedFilesList()
            let activeNotes = (quickNotesModule?.notes ?? []).filter { !$0.isDeleted }
            let info = InfoResponse(
                version: DroidLinkAppMetadata.appVersion,
                macName: macName,
                androidDevices: androidDevicesProvider?() ?? [],
                clipboard: Array((clipboardModule?.history ?? []).prefix(10)),
                sharedFiles: sharedFiles,
                notes: activeNotes
            )
            let data = (try? ProtocolCodec.encoder.encode(info)) ?? Data("{}".utf8)
            sendHttp(connection: connection, status: "200 OK", contentType: "application/json", body: data)
            return
        }

        if method == "POST" && rawPath == "/api/clipboard" {
            struct ClipReq: Codable { let text: String; let forwardAndroid: Bool? }
            struct OkResp: Codable { let ok: Bool }
            if let req = try? JSONDecoder().decode(ClipReq.self, from: bodyData) {
                let entry = ClipboardPushPayload(
                    entryId: UUID().uuidString,
                    mimeType: req.text.hasPrefix("http") ? "text/uri-list" : "text/plain",
                    text: req.text,
                    imageBase64: nil,
                    timestamp: Int64(Date().timeIntervalSince1970 * 1000),
                    sourceApp: "Web Companion"
                )
                clipboardModule?.copyItemToMacClipboard(entry, alsoPushToPhone: req.forwardAndroid ?? true)
                broadcastLiveStatus(event: "clipboard_updated")
                let json = (try? JSONEncoder().encode(OkResp(ok: true))) ?? Data("{\"ok\":true}".utf8)
                sendHttp(connection: connection, status: "200 OK", contentType: "application/json", body: json)
            } else {
                sendJsonError(connection: connection, status: "400 Bad Request", message: "Invalid JSON payload")
            }
            return
        }

        if method == "POST" && rawPath == "/api/link" {
            struct LinkReq: Codable { let url: String; let forwardAndroid: Bool? }
            struct OkResp: Codable { let ok: Bool }
            if let req = try? JSONDecoder().decode(LinkReq.self, from: bodyData),
               let url = URL(string: req.url),
               let scheme = url.scheme?.lowercased(),
               scheme == "http" || scheme == "https" {
                NSWorkspace.shared.open(url)
                if req.forwardAndroid == true {
                    fileSyncModule?.openLinkOnPhone(deviceId: nil, url: req.url)
                }
                let json = (try? JSONEncoder().encode(OkResp(ok: true))) ?? Data("{\"ok\":true}".utf8)
                sendHttp(connection: connection, status: "200 OK", contentType: "application/json", body: json)
            } else {
                sendJsonError(connection: connection, status: "400 Bad Request", message: "Valid http/https URL required")
            }
            return
        }

        // Quick Notes REST endpoints
        if method == "GET" && rawPath == "/api/notes" {
            struct NotesResp: Codable { let notes: [QuickNoteItem] }
            let activeNotes = (quickNotesModule?.notes ?? []).filter { !$0.isDeleted }
            let json = (try? ProtocolCodec.encoder.encode(NotesResp(notes: activeNotes))) ?? Data("{\"notes\":[]}".utf8)
            sendHttp(connection: connection, status: "200 OK", contentType: "application/json", body: json)
            return
        }

        if method == "POST" && rawPath == "/api/notes" {
            struct UpsertNoteReq: Codable {
                let noteId: String?
                let title: String
                let bodyMarkdown: String
                let isPinned: Bool?
            }
            struct UpsertNoteResp: Codable {
                let ok: Bool
                let note: QuickNoteItem
            }
            guard let quickNotesModule else {
                sendJsonError(connection: connection, status: "503 Service Unavailable", message: "Quick Notes module is unavailable")
                return
            }
            guard let req = try? JSONDecoder().decode(UpsertNoteReq.self, from: bodyData) else {
                sendJsonError(connection: connection, status: "400 Bad Request", message: "Invalid note JSON")
                return
            }
            let saved = quickNotesModule.upsertNote(
                noteId: req.noteId,
                title: req.title,
                bodyMarkdown: req.bodyMarkdown,
                isPinned: req.isPinned ?? false
            )
            broadcastLiveStatus(event: "notes_updated")
            let json = (try? ProtocolCodec.encoder.encode(UpsertNoteResp(ok: true, note: saved))) ?? Data("{\"ok\":true}".utf8)
            sendHttp(connection: connection, status: "200 OK", contentType: "application/json", body: json)
            return
        }

        if method == "DELETE" && rawPath.hasPrefix("/api/notes/") {
            struct OkResp: Codable { let ok: Bool }
            let rawId = String(rawPath.dropFirst("/api/notes/".count))
            let noteId = rawId.removingPercentEncoding ?? rawId
            guard !noteId.isEmpty else {
                sendJsonError(connection: connection, status: "400 Bad Request", message: "Missing noteId")
                return
            }
            quickNotesModule?.deleteNote(noteId: noteId)
            broadcastLiveStatus(event: "notes_updated")
            let json = (try? JSONEncoder().encode(OkResp(ok: true))) ?? Data("{\"ok\":true}".utf8)
            sendHttp(connection: connection, status: "200 OK", contentType: "application/json", body: json)
            return
        }

        // Chunked file download with strict path confinement
        if method == "GET" && rawPath.hasPrefix("/api/download/") {
            let encoded = String(rawPath.dropFirst("/api/download/".count))
            let decoded = encoded.removingPercentEncoding ?? encoded
            let safeName = Self.sanitizeFileName(decoded)
            let baseDir = sharedDir.standardizedFileURL.resolvingSymlinksInPath()
            let candidate = baseDir.appendingPathComponent(safeName).standardizedFileURL.resolvingSymlinksInPath()
            let basePrefix = baseDir.path.hasSuffix("/") ? baseDir.path : (baseDir.path + "/")

            guard candidate.path.hasPrefix(basePrefix),
                  let attrs = try? FileManager.default.attributesOfItem(atPath: candidate.path),
                  let fileSize = attrs[.size] as? NSNumber,
                  let readHandle = try? FileHandle(forReadingFrom: candidate) else {
                sendJsonError(connection: connection, status: "404 Not Found", message: "File not found")
                return
            }

            let safeDispositionName = safeName.replacingOccurrences(of: "\"", with: "_")
            var header = "HTTP/1.1 200 OK\r\n"
            header += "Content-Type: application/octet-stream\r\n"
            header += "Content-Length: \(fileSize.int64Value)\r\n"
            header += "Content-Disposition: attachment; filename=\"\(safeDispositionName)\"\r\n"
            header += "Connection: close\r\n"
            header += "Cache-Control: no-store\r\n\r\n"

            connection.send(content: Data(header.utf8), completion: .contentProcessed { [weak self] err in
                guard let self, err == nil else {
                    try? readHandle.close()
                    connection.cancel()
                    return
                }
                self.streamDownloadChunk(connection: connection, fileHandle: readHandle)
            })
            return
        }

        // [FEAT-21] Host-authorized Guest Drop control (start / instant revoke)
        if method == "POST" && rawPath == "/api/guest/start" {
            struct GuestStartResp: Codable {
                let ok: Bool
                let pin: String
                let expiresAtEpochMs: Int64
                let remainingSeconds: Int
                let maxUploadBytes: Int64
            }
            let session = guestDrop.startSession()
            let status = guestDrop.publicStatus()
            guestDropStatus = status
            let resp = GuestStartResp(
                ok: true,
                pin: session.pin,
                expiresAtEpochMs: Int64(session.expiresAt.timeIntervalSince1970 * 1000),
                remainingSeconds: status.remainingSeconds,
                maxUploadBytes: session.maxUploadBytes
            )
            let json = (try? JSONEncoder().encode(resp)) ?? Data("{\"ok\":true}".utf8)
            sendHttp(connection: connection, status: "200 OK", contentType: "application/json", body: json)
            return
        }

        if method == "POST" && rawPath == "/api/guest/revoke" {
            struct OkResp: Codable { let ok: Bool }
            guestDrop.revokeSession()
            guestDropStatus = guestDrop.publicStatus()
            let json = (try? JSONEncoder().encode(OkResp(ok: true))) ?? Data("{\"ok\":true}".utf8)
            sendHttp(connection: connection, status: "200 OK", contentType: "application/json", body: json)
            return
        }

        // [FEAT-21] Wireless File Browser REST API (GET /api/files/list, GET /api/files/download?path=...)
        if method == "GET" && rawPath == "/api/files/list" {
            struct BrowserEntry: Codable {
                let name: String
                let relativePath: String
                let isDirectory: Bool
                let sizeBytes: Int64
                let modifiedAtMs: Int64
            }
            struct BrowserListResp: Codable {
                let path: String
                let entries: [BrowserEntry]
            }
            let rel = queryParams["path"] ?? ""
            guard let targetDir = GuestDropSessionManager.resolveConfinedRelativePath(rel, inside: sharedDir) else {
                sendJsonError(connection: connection, status: "403 Forbidden", message: "Path escapes Wireless File Browser root")
                return
            }
            let urls = (try? FileManager.default.contentsOfDirectory(
                at: targetDir,
                includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
            )) ?? []
            let cleanBase = rel.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let entries: [BrowserEntry] = urls.compactMap { url in
                let vals = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey])
                let name = url.lastPathComponent
                let entryRel = cleanBase.isEmpty ? name : "\(cleanBase)/\(name)"
                return BrowserEntry(
                    name: name,
                    relativePath: entryRel,
                    isDirectory: vals?.isDirectory ?? false,
                    sizeBytes: Int64(vals?.fileSize ?? 0),
                    modifiedAtMs: Int64((vals?.contentModificationDate?.timeIntervalSince1970 ?? 0) * 1000)
                )
            }.sorted {
                if $0.isDirectory != $1.isDirectory { return $0.isDirectory }
                return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
            }
            let json = (try? JSONEncoder().encode(BrowserListResp(path: cleanBase, entries: entries))) ?? Data("{\"entries\":[]}".utf8)
            sendHttp(connection: connection, status: "200 OK", contentType: "application/json", body: json)
            return
        }

        if method == "GET" && rawPath == "/api/files/download" {
            let rel = queryParams["path"] ?? ""
            guard !rel.isEmpty,
                  let targetFile = GuestDropSessionManager.resolveConfinedRelativePath(rel, inside: sharedDir) else {
                sendJsonError(connection: connection, status: "403 Forbidden", message: "Invalid or out-of-bounds file path")
                return
            }
            streamConfinedFileDownload(from: targetFile, downloadName: targetFile.lastPathComponent, connection: connection)
            return
        }

        // [FEAT-21] Clipboard & Media Parity REST APIs
        if method == "GET" && rawPath == "/api/clipboard" {
            struct ClipListResp: Codable { let items: [ClipboardPushPayload] }
            let items = Array((clipboardModule?.history ?? []).prefix(25))
            let json = (try? ProtocolCodec.encoder.encode(ClipListResp(items: items))) ?? Data("{\"items\":[]}".utf8)
            sendHttp(connection: connection, status: "200 OK", contentType: "application/json", body: json)
            return
        }

        if method == "GET" && rawPath == "/api/media/state" {
            struct MediaStateResp: Codable {
                let available: Bool
                let nowPlaying: MediaStatePayload?
            }
            let current = mediaModule?.mediaStateByDevice.values.first
            let json = (try? ProtocolCodec.encoder.encode(MediaStateResp(available: mediaModule != nil, nowPlaying: current))) ?? Data("{\"available\":false}".utf8)
            sendHttp(connection: connection, status: "200 OK", contentType: "application/json", body: json)
            return
        }

        if method == "POST" && rawPath == "/api/media/command" {
            struct MediaCmdReq: Codable {
                let command: String
                let volumePercent: Int?
                let seekPositionMs: Int64?
            }
            struct OkResp: Codable { let ok: Bool }
            guard let mediaModule else {
                sendJsonError(connection: connection, status: "503 Service Unavailable", message: "Media module unavailable")
                return
            }
            guard let req = try? JSONDecoder().decode(MediaCmdReq.self, from: bodyData) else {
                sendJsonError(connection: connection, status: "400 Bad Request", message: "Invalid media command JSON")
                return
            }
            switch req.command.lowercased() {
            case "play_pause": mediaModule.togglePlayPause()
            case "next": mediaModule.nextTrack()
            case "previous": mediaModule.previousTrack()
            case "volume_set":
                guard let pct = req.volumePercent else {
                    sendJsonError(connection: connection, status: "400 Bad Request", message: "volumePercent required")
                    return
                }
                mediaModule.setVolume(percent: pct)
            case "seek":
                guard let pos = req.seekPositionMs else {
                    sendJsonError(connection: connection, status: "400 Bad Request", message: "seekPositionMs required")
                    return
                }
                mediaModule.seek(positionMs: pos)
            default:
                sendJsonError(connection: connection, status: "400 Bad Request", message: "Unsupported media command")
                return
            }
            broadcastLiveStatus(event: "media_command")
            let json = (try? JSONEncoder().encode(OkResp(ok: true))) ?? Data("{\"ok\":true}".utf8)
            sendHttp(connection: connection, status: "200 OK", contentType: "application/json", body: json)
            return
        }

        sendJsonError(connection: connection, status: "404 Not Found", message: "Endpoint not found")
    }

    private nonisolated func streamConfinedFileDownload(from fileURL: URL, downloadName: String, connection: NWConnection) {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
              (attrs[.type] as? FileAttributeType) == .typeRegular,
              let fileSize = attrs[.size] as? NSNumber,
              let readHandle = try? FileHandle(forReadingFrom: fileURL) else {
            sendJsonError(connection: connection, status: "404 Not Found", message: "File not found")
            return
        }
        let safeDispositionName = downloadName.replacingOccurrences(of: "\"", with: "_")
        var header = "HTTP/1.1 200 OK\r\n"
        header += "Content-Type: application/octet-stream\r\n"
        header += "Content-Length: \(fileSize.int64Value)\r\n"
        header += "Content-Disposition: attachment; filename=\"\(safeDispositionName)\"\r\n"
        header += "Connection: close\r\n"
        header += "Cache-Control: no-store\r\n\r\n"

        connection.send(content: Data(header.utf8), completion: .contentProcessed { [weak self] err in
            guard let self, err == nil else {
                try? readHandle.close()
                connection.cancel()
                return
            }
            self.streamDownloadChunk(connection: connection, fileHandle: readHandle)
        })
    }

    private nonisolated func handleConfinedStreamingUpload(
        destURL: URL,
        safeName: String,
        contentLength: Int64,
        initialBody: Data,
        connection: NWConnection,
        isGuestDrop: Bool
    ) {
        FileManager.default.createFile(atPath: destURL.path, contents: nil)
        guard let fileHandle = try? FileHandle(forWritingTo: destURL) else {
            sendJsonError(connection: connection, status: "500 Internal Server Error", message: "Unable to create destination file")
            return
        }
        var written: Int64 = 0
        if !initialBody.isEmpty && contentLength > 0 {
            let firstSlice = initialBody.prefix(Int(min(Int64(initialBody.count), contentLength)))
            do {
                try fileHandle.write(contentsOf: firstSlice)
                written += Int64(firstSlice.count)
            } catch {
                try? fileHandle.close()
                try? FileManager.default.removeItem(at: destURL)
                sendJsonError(connection: connection, status: "500 Internal Server Error", message: error.localizedDescription)
                return
            }
        }
        streamUploadChunk(
            connection: connection,
            fileHandle: fileHandle,
            destURL: destURL,
            safeName: safeName,
            forwardAndroid: false,
            writtenSoFar: written,
            totalExpected: contentLength,
            isGuestDrop: isGuestDrop
        )
    }

    private nonisolated static func extractBearerOrQueryToken(headers: [String: String], queryParams: [String: String]) -> String? {
        if let auth = headers["authorization"], auth.lowercased().hasPrefix("bearer ") {
            return String(auth.dropFirst(7)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let headerToken = headers["x-droidlink-token"] ?? headers["x-guest-token"] {
            return headerToken.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return queryParams["token"]?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private nonisolated static func clientRateLimitKey(from connection: NWConnection, headers: [String: String]) -> String {
        if case .hostPort(let host, _) = connection.endpoint {
            return "\(host)"
        }
        return headers["x-forwarded-for"] ?? "local-peer"
    }

    private nonisolated func streamDownloadChunk(connection: NWConnection, fileHandle: FileHandle) {
        let chunk = (try? fileHandle.read(upToCount: Self.streamChunkSize)) ?? Data()
        if chunk.isEmpty {
            try? fileHandle.close()
            connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
                connection.cancel()
            })
            return
        }
        connection.send(content: chunk, completion: .contentProcessed { [weak self] err in
            guard let self, err == nil else {
                try? fileHandle.close()
                connection.cancel()
                return
            }
            self.streamDownloadChunk(connection: connection, fileHandle: fileHandle)
        })
    }

    // MARK: - RFC 6455 WebSocket Upgrade & Framing

    private nonisolated func upgradeToWebSocket(connection: NWConnection, clientKey: String) {
        let magic = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
        let digest = Insecure.SHA1.hash(data: Data((clientKey + magic).utf8))
        let accept = Data(digest).base64EncodedString()

        let handshake = "HTTP/1.1 101 Switching Protocols\r\n" +
            "Upgrade: websocket\r\n" +
            "Connection: Upgrade\r\n" +
            "Sec-WebSocket-Accept: \(accept)\r\n\r\n"

        connection.send(content: Data(handshake.utf8), completion: .contentProcessed { [weak self] err in
            guard let self, err == nil else {
                connection.cancel()
                return
            }
            let id = ObjectIdentifier(connection)
            self.wsLock.lock()
            self.webSocketClients[id] = connection
            let count = self.webSocketClients.count
            self.wsLock.unlock()

            Task { @MainActor in
                self.connectedWebSocketClients = count
                self.broadcastLiveStatus(event: "connected")
            }
            self.readWebSocketFrame(on: connection, id: id)
        })
    }

    private nonisolated func readWebSocketFrame(on connection: NWConnection, id: ObjectIdentifier) {
        connection.receive(minimumIncompleteLength: 2, maximumLength: 2) { [weak self] hdr, _, isComplete, err in
            guard let self, err == nil, !isComplete, let hdr, hdr.count == 2 else {
                self?.removeWebSocketClient(id: id, connection: connection)
                return
            }
            let opcode = hdr[0] & 0x0F
            let masked = (hdr[1] & 0x80) != 0
            let lenCode = Int(hdr[1] & 0x7F)

            if opcode == 0x8 { // Close frame
                self.removeWebSocketClient(id: id, connection: connection)
                return
            }

            let extraLenBytes = (lenCode == 126) ? 2 : (lenCode == 127 ? 8 : 0)
            let maskBytes = masked ? 4 : 0
            let metaNeeded = extraLenBytes + maskBytes

            let readPayload: (Int, Data?) -> Void = { payloadLen, maskKey in
                guard payloadLen <= 65_536 else {
                    self.removeWebSocketClient(id: id, connection: connection)
                    return
                }
                if payloadLen == 0 {
                    if opcode == 0x9 { // Ping -> Pong
                        connection.send(content: Self.makeWebSocketPongFrame(Data()), completion: .contentProcessed { _ in })
                    }
                    self.readWebSocketFrame(on: connection, id: id)
                    return
                }
                connection.receive(minimumIncompleteLength: payloadLen, maximumLength: payloadLen) { data, _, _, pErr in
                    guard pErr == nil, var payload = data, payload.count == payloadLen else {
                        self.removeWebSocketClient(id: id, connection: connection)
                        return
                    }
                    if let maskKey, maskKey.count == 4 {
                        for i in 0..<payload.count {
                            payload[i] ^= maskKey[i % 4]
                        }
                    }
                    if opcode == 0x9 {
                        connection.send(content: Self.makeWebSocketPongFrame(payload), completion: .contentProcessed { _ in })
                    }
                    self.readWebSocketFrame(on: connection, id: id)
                }
            }

            if metaNeeded == 0 {
                readPayload(lenCode, nil)
                return
            }

            connection.receive(minimumIncompleteLength: metaNeeded, maximumLength: metaNeeded) { meta, _, _, mErr in
                guard mErr == nil, let meta, meta.count == metaNeeded else {
                    self.removeWebSocketClient(id: id, connection: connection)
                    return
                }
                let actualLen: Int
                if lenCode == 126 {
                    actualLen = Int(meta.subdata(in: 0..<2).withUnsafeBytes { $0.loadUnaligned(as: UInt16.self).bigEndian })
                } else if lenCode == 127 {
                    actualLen = Int(meta.subdata(in: 0..<8).withUnsafeBytes { $0.loadUnaligned(as: UInt64.self).bigEndian })
                } else {
                    actualLen = lenCode
                }
                let maskKey = masked ? meta.subdata(in: extraLenBytes..<(extraLenBytes + 4)) : nil
                readPayload(actualLen, maskKey)
            }
        }
    }

    private nonisolated func removeWebSocketClient(id: ObjectIdentifier, connection: NWConnection) {
        connection.cancel()
        wsLock.lock()
        webSocketClients.removeValue(forKey: id)
        let count = webSocketClients.count
        wsLock.unlock()
        Task { @MainActor in
            self.connectedWebSocketClients = count
        }
    }

    private func closeAllWebSockets() {
        wsLock.lock()
        let clients = Array(webSocketClients.values)
        webSocketClients.removeAll()
        wsLock.unlock()
        clients.forEach { $0.cancel() }
        connectedWebSocketClients = 0
    }

    private nonisolated static func makeWebSocketTextFrame(_ payload: Data) -> Data {
        makeWebSocketFrame(opcode: 0x1, payload: payload)
    }

    private nonisolated static func makeWebSocketPongFrame(_ payload: Data) -> Data {
        makeWebSocketFrame(opcode: 0xA, payload: payload)
    }

    private nonisolated static func makeWebSocketFrame(opcode: UInt8, payload: Data) -> Data {
        var frame = Data()
        frame.append(0x80 | (opcode & 0x0F))
        if payload.count < 126 {
            frame.append(UInt8(payload.count))
        } else if payload.count <= Int(UInt16.max) {
            frame.append(126)
            var len = UInt16(payload.count).bigEndian
            frame.append(Data(bytes: &len, count: 2))
        } else {
            frame.append(127)
            var len = UInt64(payload.count).bigEndian
            frame.append(Data(bytes: &len, count: 8))
        }
        frame.append(payload)
        return frame
    }

    // MARK: - HTTP Response & Utility Helpers

    private nonisolated func sendJsonError(connection: NWConnection, status: String, message: String) {
        struct ErrorResp: Codable { let ok: Bool; let error: String }
        let json = (try? JSONEncoder().encode(ErrorResp(ok: false, error: message))) ?? Data("{\"ok\":false}".utf8)
        sendHttp(connection: connection, status: status, contentType: "application/json", body: json)
    }

    private nonisolated func sendHttp(
        connection: NWConnection,
        status: String,
        contentType: String,
        extraHeaders: [String: String] = [:],
        body: Data
    ) {
        var header = "HTTP/1.1 \(status)\r\n"
        header += "Content-Type: \(contentType)\r\n"
        header += "Content-Length: \(body.count)\r\n"
        header += "Connection: close\r\n"
        header += "Cache-Control: no-store\r\n"
        header += "X-Content-Type-Options: nosniff\r\n"
        for (k, v) in extraHeaders {
            header += "\(k): \(v)\r\n"
        }
        header += "\r\n"

        var responseData = Data(header.utf8)
        responseData.append(body)

        connection.send(content: responseData, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    private nonisolated static func parseQueryParams(_ query: String) -> [String: String] {
        var out: [String: String] = [:]
        for pair in query.split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard let kRaw = kv.first else { continue }
            let k = String(kRaw).removingPercentEncoding ?? String(kRaw)
            let v = kv.count > 1 ? (String(kv[1]).removingPercentEncoding ?? String(kv[1])) : ""
            out[k] = v
        }
        return out
    }

    private nonisolated static func sanitizeFileName(_ raw: String) -> String {
        let base = URL(fileURLWithPath: raw).lastPathComponent
        let cleaned = base.replacingOccurrences(of: "[/\\\\:*?\"<>|\\r\\n]", with: "_", options: .regularExpression)
        if cleaned.isEmpty || cleaned == "." || cleaned == ".." {
            return "file_\(Int(Date().timeIntervalSince1970)).bin"
        }
        return cleaned
    }

    private nonisolated static func uniqueDestinationURL(in dir: URL, fileName: String) -> URL {
        let base = dir.appendingPathComponent(fileName)
        if !FileManager.default.fileExists(atPath: base.path) { return base }
        let stem = base.deletingPathExtension().lastPathComponent
        let ext = base.pathExtension
        let suffix = Int(Date().timeIntervalSince1970)
        return dir.appendingPathComponent(ext.isEmpty ? "\(stem)_\(suffix)" : "\(stem)_\(suffix).\(ext)")
    }

    private nonisolated static func generateRandomHex(byteCount: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        _ = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    private nonisolated static func generateSixDigitPin() -> String {
        var value: UInt32 = 0
        _ = SecRandomCopyBytes(kSecRandomDefault, MemoryLayout<UInt32>.size, &value)
        return String(format: "%06u", value % 1_000_000)
    }

    private func generateQR(for text: String) -> NSImage? {
        guard let data = text.data(using: .utf8) else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = data
        filter.correctionLevel = "M"
        guard let out = filter.outputImage else { return nil }
        let scale = max(1.0, floor(420.0 / max(1.0, out.extent.width)))
        let scaled = out.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cg = ciContext.createCGImage(scaled, from: scaled.extent) else { return nil }
        let img = NSImage(size: NSSize(width: scaled.extent.width, height: scaled.extent.height))
        img.lockFocus()
        NSGraphicsContext.current?.imageInterpolation = .none
        NSImage(cgImage: cg, size: img.size).draw(in: NSRect(origin: .zero, size: img.size))
        img.unlockFocus()
        return img
    }

    private static func loadCompanionHtml() -> Data {
        let candidates: [URL?] = [
            Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "web-companion"),
            Bundle.main.url(forResource: "index", withExtension: "html"),
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("web-companion/index.html"),
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("../web-companion/index.html")
        ]
        for url in candidates.compactMap({ $0 }) {
            if let data = try? Data(contentsOf: url), !data.isEmpty {
                return data
            }
        }
        let fallback = """
        <!doctype html><html><body style="font-family:-apple-system;padding:24px">
        <h2>DroidLink v3.1.0 Web Companion</h2>
        <p>Place <code>web-companion/index.html</code> in your app bundle or working directory.</p>
        </body></html>
        """
        return Data(fallback.utf8)
    }
}

// MARK: - SwiftUI iPhone Web Companion Share View

public struct WebCompanionShareView: View {
    @ObservedObject private var server: LocalWebCompanionServer

    public init(server: LocalWebCompanionServer) {
        self.server = server
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .top, spacing: 24) {
                    // Pure white 24pt quiet-zone QR card with embedded one-time session token
                    ZStack {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(Color.white)
                            .shadow(color: .black.opacity(0.12), radius: 8, x: 0, y: 3)
                        if let img = server.qrImage {
                            Image(nsImage: img)
                                .interpolation(.none)
                                .resizable()
                                .scaledToFit()
                                .frame(width: 184, height: 184)
                                .padding(24)
                        } else {
                            ProgressView().frame(width: 184, height: 184).padding(24)
                        }
                    }
                    .fixedSize()
                    .environment(\.colorScheme, .light)

                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            Circle()
                                .fill(server.isRunning ? Color(red: 0.06, green: 0.73, blue: 0.51) : Color.secondary)
                                .frame(width: 8, height: 8)
                            Text(server.isRunning ? "Web Companion Active (Token + PIN Protected)" : "Server Stopped")
                                .font(.headline)
                        }

                        Text("Scan the QR code to sign in automatically, or visit the URL below and enter the 6-digit session PIN. Uploads stream directly to disk with zero RAM spikes.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)

                        HStack(spacing: 12) {
                            Text(server.companionURLString)
                                .font(.system(.callout, design: .monospaced))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.12)))
                                .textSelection(.enabled)

                            HStack(spacing: 6) {
                                Image(systemName: "lock.fill")
                                    .foregroundStyle(.blue)
                                Text("PIN: \(server.sessionPin)")
                                    .font(.system(.callout, design: .monospaced).bold())
                                    .textSelection(.enabled)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(RoundedRectangle(cornerRadius: 8).fill(Color.blue.opacity(0.12)))
                        }

                        HStack(spacing: 10) {
                            Button(server.isRunning ? "Refresh IP" : "Start Server") {
                                if server.isRunning { server.refreshEndpointAndQR() } else { server.start() }
                            }
                            .buttonStyle(.borderedProminent)

                            Button("Rotate PIN & Token") {
                                server.rotateSessionCredentials()
                            }
                            .buttonStyle(.bordered)

                            Button("Add Files for iPhone…") {
                                pickFilesForIPhone()
                            }
                            .buttonStyle(.bordered)
                        }

                        HStack(spacing: 14) {
                            Text("Live WebSockets: \(server.connectedWebSocketClients)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            if server.receivedFromIPhoneCount > 0 {
                                Text("Received \(server.receivedFromIPhoneCount) file(s) in ~/Downloads/DroidLink/iPhone")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    Spacer()
                }
                .padding(20)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color.primary.opacity(0.08), lineWidth: 0.5))

                // [FEAT-21] 10-Minute Ephemeral Guest Drop Control Card
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        HStack(spacing: 8) {
                            Circle()
                                .fill(server.guestDropStatus.active ? ContinuityTheme.emerald : Color.secondary)
                                .frame(width: 8, height: 8)
                            Text("10-Minute Temporary Guest Drop")
                                .font(.headline)
                        }
                        Spacer()
                        if server.guestDropStatus.active {
                            Button("Revoke Guest Session", role: .destructive) {
                                server.revokeGuestDropSession()
                            }
                            .buttonStyle(.bordered)
                        } else {
                            Button("Start 10-Min Guest Drop") {
                                _ = server.startGuestDropSession()
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(ContinuityTheme.emerald)
                        }
                    }

                    if server.guestDropStatus.active {
                        let guestURL = server.companionURLString.isEmpty ? "http://localhost:47980/guest" : "\(server.companionURLString)/guest"
                        HStack(spacing: 12) {
                            Text(guestURL)
                                .font(.system(.callout, design: .monospaced))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.12)))
                                .textSelection(.enabled)

                            if let pin = server.activeGuestDropPin ?? server.guestDrop.currentHostSession()?.pin {
                                HStack(spacing: 6) {
                                    Image(systemName: "key.fill")
                                        .foregroundStyle(ContinuityTheme.emerald)
                                    Text("Guest PIN: \(pin)")
                                        .font(.system(.callout, design: .monospaced).bold())
                                        .textSelection(.enabled)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(RoundedRectangle(cornerRadius: 8).fill(ContinuityTheme.emerald.opacity(0.14)))
                            }

                            Spacer()
                            if let expiresMs = server.guestDropStatus.expiresAtEpochMs {
                                let expiryDate = Date(timeIntervalSince1970: Double(expiresMs) / 1000.0)
                                Text(expiryDate, style: .timer)
                                    .font(.system(.caption, design: .monospaced).weight(.semibold))
                                    .foregroundStyle(ContinuityTheme.skyBlue)
                            }
                        }
                        Text("Guests can upload or download files strictly inside ~/Downloads/DroidLink/GuestDrop with a 4-digit PIN and zero clipboard/notes access.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Generate an ephemeral 4-digit PIN valid for 10 minutes so nearby guests can drop files from any browser without seeing your clipboard or Quick Notes.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(16)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color.primary.opacity(0.08), lineWidth: 0.5))

                VStack(alignment: .leading, spacing: 10) {
                    Text("Files Available to Download on iPhone")
                        .font(.headline)

                    if server.sharedFiles.isEmpty {
                        Text("Click \"Add Files for iPhone…\" to share documents or media directly to iPhone Safari.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 12)
                    } else {
                        ForEach(server.sharedFiles) { item in
                            HStack {
                                Image(systemName: "doc.fill").foregroundStyle(Color(red: 0.15, green: 0.39, blue: 0.92))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.name).font(.subheadline.weight(.medium))
                                    Text(ByteCountFormatter.string(fromByteCount: item.sizeBytes, countStyle: .file))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button(role: .destructive) {
                                    server.removeSharedFile(item)
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(10)
                            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
                            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.08), lineWidth: 0.5))
                        }
                    }
                }
            }
            .padding(20)
        }
        .onAppear {
            if !server.isRunning { server.start() }
        }
    }

    private func pickFilesForIPhone() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        if panel.runModal() == .OK {
            server.addFilesToShareWithIPhone(panel.urls)
        }
    }
}
