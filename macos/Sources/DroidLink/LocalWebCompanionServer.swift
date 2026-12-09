import Foundation
import AppKit
import SwiftUI
import Network
import CoreImage.CIFilterBuiltins

public struct SharedWebFileItem: Codable, Identifiable, Equatable, Sendable {
    public var id: String { name }
    public let name: String
    public let sizeBytes: Int64
    public let path: String
}

/// Zero-dependency local HTTP/1.1 server on port 47980 enabling any iPhone (or browser on LAN)
/// to transfer photos/files/clipboard/links with Mac & connected Android devices over Safari with zero app install.
@MainActor
public final class LocalWebCompanionServer: ObservableObject {
    @Published public private(set) var isRunning: Bool = false
    @Published public private(set) var companionURLString: String = ""
    @Published public private(set) var qrImage: NSImage?
    @Published public private(set) var sharedFiles: [SharedWebFileItem] = []
    @Published public private(set) var receivedFromIPhoneCount: Int = 0

    public static let webPort: UInt16 = 47980

    private let macName: String
    private let downloadsDir: URL
    private let sharedDir: URL
    private weak var clipboardModule: ClipboardHistoryModule?
    private weak var fileSyncModule: FileAndFolderSyncModule?
    private var androidDevicesProvider: (() -> [String])?
    private var listener: NWListener?
    private let serverQueue = DispatchQueue(label: "com.droidlink.macos.webcompanion", qos: .userInitiated)
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private var cachedHtml: Data = Data()

    public init(
        macName: String = Host.current().localizedName ?? "Mac",
        clipboardModule: ClipboardHistoryModule? = nil,
        fileSyncModule: FileAndFolderSyncModule? = nil,
        androidDevicesProvider: (() -> [String])? = nil
    ) {
        self.macName = macName
        self.clipboardModule = clipboardModule
        self.fileSyncModule = fileSyncModule
        self.androidDevicesProvider = androidDevicesProvider

        let home = FileManager.default.homeDirectoryForCurrentUser
        self.downloadsDir = home.appendingPathComponent("Downloads/DroidLink/iPhone", isDirectory: true)
        self.sharedDir = home.appendingPathComponent("Downloads/DroidLink/SharedForIPhone", isDirectory: true)
        try? FileManager.default.createDirectory(at: downloadsDir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: sharedDir, withIntermediateDirectories: true)

        self.cachedHtml = Self.loadCompanionHtml()
        refreshSharedFilesList()
    }

    public func start() {
        guard listener == nil else { return }
        guard let port = NWEndpoint.Port(rawValue: Self.webPort) else { return }

        do {
            let listener = try NWListener(using: .tcp, on: port)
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
        isRunning = false
    }

    public func refreshEndpointAndQR() {
        let ip = QRPairingController.discoverLocalIPv4Addresses().first ?? "127.0.0.1"
        let url = "http://\(ip):\(Self.webPort)"
        companionURLString = url
        qrImage = generateQR(for: url)
    }

    public func addFilesToShareWithIPhone(_ urls: [URL]) {
        for url in urls {
            let dest = sharedDir.appendingPathComponent(url.lastPathComponent)
            try? FileManager.default.removeItem(at: dest)
            try? FileManager.default.copyItem(at: url, to: dest)
        }
        refreshSharedFilesList()
    }

    public func removeSharedFile(_ item: SharedWebFileItem) {
        try? FileManager.default.removeItem(atPath: item.path)
        refreshSharedFilesList()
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

    // MARK: - HTTP/1.1 Connection Handling

    private nonisolated func handleClientConnection(_ connection: NWConnection) {
        connection.start(queue: serverQueue)
        readHttpRequest(on: connection, buffer: Data(), expectedBodyLen: nil, headerEndIndex: nil)
    }

    private nonisolated func readHttpRequest(
        on connection: NWConnection,
        buffer: Data,
        expectedBodyLen: Int?,
        headerEndIndex: Int?
    ) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 262_144) { [weak self] chunk, _, isComplete, error in
            guard let self else {
                connection.cancel()
                return
            }
            var acc = buffer
            if let chunk { acc.append(chunk) }

            var bodyLen = expectedBodyLen
            var hdrEnd = headerEndIndex

            if hdrEnd == nil, let range = acc.range(of: Data("\r\n\r\n".utf8)) {
                hdrEnd = range.upperBound
                let headerText = String(data: acc[..<range.lowerBound], encoding: .utf8) ?? ""
                bodyLen = Self.parseContentLength(from: headerText)
            }

            if let endIdx = hdrEnd {
                let neededTotal = endIdx + (bodyLen ?? 0)
                if acc.count >= neededTotal || isComplete {
                    let headerData = Data(acc[..<endIdx])
                    let bodyData = acc.count > endIdx ? Data(acc[endIdx..<min(acc.count, neededTotal)]) : Data()
                    Task { @MainActor in
                        await self.routeHttpRequest(headerData: headerData, bodyData: bodyData, connection: connection)
                    }
                    return
                }
            }

            if isComplete || error != nil {
                connection.cancel()
                return
            }

            self.readHttpRequest(on: connection, buffer: acc, expectedBodyLen: bodyLen, headerEndIndex: hdrEnd)
        }
    }

    private func routeHttpRequest(headerData: Data, bodyData: Data, connection: NWConnection) async {
        let headerStr = String(data: headerData, encoding: .utf8) ?? ""
        let lines = headerStr.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else {
            sendHttp(connection: connection, status: "400 Bad Request", contentType: "text/plain", body: Data("Bad Request".utf8))
            return
        }

        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else {
            sendHttp(connection: connection, status: "400 Bad Request", contentType: "text/plain", body: Data("Bad Request".utf8))
            return
        }

        let method = String(parts[0]).uppercased()
        let rawPath = String(parts[1]).components(separatedBy: "?").first ?? "/"

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            if let colon = line.firstIndex(of: ":") {
                let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let val = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                headers[key] = val
            }
        }

        if method == "GET" && (rawPath == "/" || rawPath == "/index.html") {
            sendHttp(connection: connection, status: "200 OK", contentType: "text/html; charset=utf-8", body: cachedHtml)
            return
        }

        if method == "GET" && rawPath == "/api/info" {
            struct InfoResponse: Codable {
                let macName: String
                let androidDevices: [String]
                let clipboard: [ClipboardPushPayload]
                let sharedFiles: [SharedWebFileItem]
            }
            refreshSharedFilesList()
            let info = InfoResponse(
                macName: macName,
                androidDevices: androidDevicesProvider?() ?? [],
                clipboard: Array((clipboardModule?.history ?? []).prefix(10)),
                sharedFiles: sharedFiles
            )
            let data = (try? ProtocolCodec.encoder.encode(info)) ?? Data("{}".utf8)
            sendHttp(connection: connection, status: "200 OK", contentType: "application/json", body: data)
            return
        }

        if method == "POST" && rawPath == "/api/upload" {
            let encodedName = headers["x-file-name"] ?? "iPhone_Upload_\(Int(Date().timeIntervalSince1970)).bin"
            let decodedName = encodedName.removingPercentEncoding ?? encodedName
            let safeName = URL(fileURLWithPath: decodedName).lastPathComponent
            let destURL = uniqueDestinationURL(in: downloadsDir, fileName: safeName)

            do {
                try bodyData.write(to: destURL, options: [.atomic])
                receivedFromIPhoneCount += 1

                if headers["x-forward-android"] == "1",
                   let firstAndroid = androidDevicesProvider?().first {
                    fileSyncModule?.sendFiles([destURL], toDeviceId: firstAndroid)
                }

                let okJson = Data("{\"ok\":true,\"fileName\":\"\(safeName)\"}".utf8)
                sendHttp(connection: connection, status: "200 OK", contentType: "application/json", body: okJson)
            } catch {
                sendHttp(connection: connection, status: "500 Internal Server Error", contentType: "text/plain", body: Data(error.localizedDescription.utf8))
            }
            return
        }

        if method == "POST" && rawPath == "/api/clipboard" {
            struct ClipReq: Codable { let text: String; let forwardAndroid: Bool? }
            if let req = try? JSONDecoder().decode(ClipReq.self, from: bodyData) {
                let entry = ClipboardPushPayload(
                    entryId: UUID().uuidString,
                    mimeType: req.text.hasPrefix("http") ? "text/uri-list" : "text/plain",
                    text: req.text,
                    imageBase64: nil,
                    timestamp: Int64(Date().timeIntervalSince1970 * 1000),
                    sourceApp: "iPhone Safari"
                )
                clipboardModule?.copyItemToMacClipboard(entry, alsoPushToPhone: req.forwardAndroid ?? true)
                sendHttp(connection: connection, status: "200 OK", contentType: "application/json", body: Data("{\"ok\":true}".utf8))
            } else {
                sendHttp(connection: connection, status: "400 Bad Request", contentType: "text/plain", body: Data("Invalid JSON".utf8))
            }
            return
        }

        if method == "POST" && rawPath == "/api/link" {
            struct LinkReq: Codable { let url: String; let forwardAndroid: Bool? }
            if let req = try? JSONDecoder().decode(LinkReq.self, from: bodyData) {
                if let url = URL(string: req.url), url.scheme == "http" || url.scheme == "https" {
                    NSWorkspace.shared.open(url)
                }
                if req.forwardAndroid == true {
                    fileSyncModule?.openLinkOnPhone(deviceId: nil, url: req.url)
                }
                sendHttp(connection: connection, status: "200 OK", contentType: "application/json", body: Data("{\"ok\":true}".utf8))
            } else {
                sendHttp(connection: connection, status: "400 Bad Request", contentType: "text/plain", body: Data("Invalid JSON".utf8))
            }
            return
        }

        if method == "GET" && rawPath.hasPrefix("/api/download/") {
            let encoded = String(rawPath.dropFirst("/api/download/".count))
            let decoded = encoded.removingPercentEncoding ?? encoded
            let safeName = URL(fileURLWithPath: decoded).lastPathComponent
            let fileURL = sharedDir.appendingPathComponent(safeName)
            if let fileData = try? Data(contentsOf: fileURL) {
                sendHttp(
                    connection: connection,
                    status: "200 OK",
                    contentType: "application/octet-stream",
                    extraHeaders: ["Content-Disposition": "attachment; filename=\"\(safeName)\""],
                    body: fileData
                )
            } else {
                sendHttp(connection: connection, status: "404 Not Found", contentType: "text/plain", body: Data("File not found".utf8))
            }
            return
        }

        sendHttp(connection: connection, status: "404 Not Found", contentType: "text/plain", body: Data("Not Found".utf8))
    }

    private func sendHttp(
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

    private nonisolated static func parseContentLength(from header: String) -> Int {
        for line in header.components(separatedBy: "\r\n") {
            let lower = line.lowercased()
            if lower.hasPrefix("content-length:") {
                let val = lower.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)
                return Int(val) ?? 0
            }
        }
        return 0
    }

    private func uniqueDestinationURL(in dir: URL, fileName: String) -> URL {
        let base = dir.appendingPathComponent(fileName)
        if !FileManager.default.fileExists(atPath: base.path) { return base }
        let stem = base.deletingPathExtension().lastPathComponent
        let ext = base.pathExtension
        let suffix = Int(Date().timeIntervalSince1970)
        return dir.appendingPathComponent(ext.isEmpty ? "\(stem)_\(suffix)" : "\(stem)_\(suffix).\(ext)")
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
        <h2>DroidLink Web Companion</h2>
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
                    // Pure white 24pt quiet-zone QR card for iPhone Safari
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
                            Text(server.isRunning ? "iPhone Web Server Active" : "Server Stopped")
                                .font(.headline)
                        }

                        Text("Scan with iPhone Camera to open in Safari. Transfer full-resolution photos, files, clipboard items, and links over local Wi-Fi with zero app install.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)

                        Text(server.companionURLString)
                            .font(.system(.callout, design: .monospaced))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.12)))
                            .textSelection(.enabled)

                        HStack(spacing: 10) {
                            Button(server.isRunning ? "Refresh IP" : "Start Server") {
                                if server.isRunning { server.refreshEndpointAndQR() } else { server.start() }
                            }
                            .buttonStyle(.borderedProminent)

                            Button("Add Files for iPhone…") {
                                pickFilesForIPhone()
                            }
                            .buttonStyle(.bordered)
                        }

                        if server.receivedFromIPhoneCount > 0 {
                            Text("Received \(server.receivedFromIPhoneCount) file(s) in ~/Downloads/DroidLink/iPhone")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                }
                .padding(20)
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
