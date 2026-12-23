import Foundation
import AppKit
import SwiftUI
import CoreImage
import CoreImage.CIFilterBuiltins
import Network
import CryptoKit
import Security

public struct NearbyBeaconPacket: Codable, Sendable {
    public let v: Int
    public let deviceId: String
    public let deviceName: String
    public let platform: String
    public let ips: [String]
    public let wsPort: Int
    public let certFingerprint: String
    public let pairingToken: String?
    public let pairingOpen: Bool
}

public struct PendingOneTapPairRequest: Identifiable, Equatable, Sendable {
    public var id: String { deviceId }
    public let deviceId: String
    public let deviceName: String
    public let deviceModel: String
    public let certFingerprint: String
    public let certPem: String
    public let sourceIp: String?
    public let wsPort: UInt16
    public let filePort: UInt16
    public let replaceExisting: Bool
}

/// Manages sub-second QR pairing code generation, pure white 24pt quiet-zone QR rendering,
/// mDNS (`_droidlink._tcp`) + UDP nearby 1-tap beacon advertising, and pairing token validation.
@MainActor
public final class QRPairingController: ObservableObject {
    @Published public private(set) var currentQRUri: String = ""
    @Published public private(set) var qrImage: NSImage?
    @Published public private(set) var activePairingToken: String = ""
    @Published public private(set) var tokenExpiresAt: Date = Date()
    @Published public private(set) var isPairingWindowOpen: Bool = false
    @Published public private(set) var localHostIps: [String] = []
    @Published public private(set) var pendingOneTapRequest: PendingOneTapPairRequest?

    public let localDeviceId: String
    public let localDeviceName: String
    public let localCertFingerprint: String
    public let localCertPem: String
    public let wsPort: UInt16
    public let filePort: UInt16

    private let trustStore: DeviceTrustStore
    private var beaconTask: Task<Void, Never>?
    private var tokenRefreshTask: Task<Void, Never>?
    private var mdnsListener: NWListener?
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    public init(
        localDeviceId: String,
        localDeviceName: String = Host.current().localizedName ?? "Mac",
        localCertFingerprint: String,
        localCertPem: String,
        wsPort: UInt16 = DroidLinkPorts.wsPort,
        filePort: UInt16 = DroidLinkPorts.filePort,
        trustStore: DeviceTrustStore
    ) {
        self.localDeviceId = localDeviceId
        self.localDeviceName = localDeviceName
        self.localCertFingerprint = DeviceTrustStore.normalizeFingerprint(localCertFingerprint)
        self.localCertPem = localCertPem
        self.wsPort = wsPort
        self.filePort = filePort
        self.trustStore = trustStore
    }

    public func openPairingWindow() {
        isPairingWindowOpen = true
        rotatePairingToken()
        startNearbyBeacon()
        startMdnsAdvertisement()

        tokenRefreshTask?.cancel()
        tokenRefreshTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 150_000_000_000) // Rotate every 150s (valid 180s)
                guard let self, self.isPairingWindowOpen else { break }
                self.rotatePairingToken()
            }
        }
    }

    public func closePairingWindow() {
        isPairingWindowOpen = false
        tokenRefreshTask?.cancel()
        tokenRefreshTask = nil
        stopNearbyBeacon()
    }

    public func rotatePairingToken() {
        var bytes = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        activePairingToken = bytes.map { String(format: "%02x", $0) }.joined()
        tokenExpiresAt = Date().addingTimeInterval(180)
        localHostIps = Self.discoverLocalIPv4Addresses()

        let payload = CompactQRPayload(
            id: localDeviceId,
            n: localDeviceName,
            h: localHostIps,
            p: Int(wsPort),
            fp: localCertFingerprint,
            t: activePairingToken
        )

        if let uri = try? payload.encodeURI() {
            currentQRUri = uri
            qrImage = generateCrispQRImage(from: uri, targetPixelSize: 512)
        }
    }

    /// Validates an incoming `pair_request` from an Android phone.
    /// - If `pairingToken` matches our active QR token (or nearby 1-tap token), accepts immediately and overwrites any stale cert pin.
    /// - If `pairingToken == "nearby-1tap"` while pairing window is open, queues a 1-tap approval prompt for the user.
    public func handlePairRequest(
        _ req: PairRequestPayload,
        sourceIp: String?
    ) -> PairResponsePayload? {
        let now = Date()
        let tokenMatches = isPairingWindowOpen &&
            now <= tokenExpiresAt &&
            !activePairingToken.isEmpty &&
            req.pairingToken == activePairingToken

        if tokenMatches {
            let record = PairedDeviceRecord(
                deviceId: req.deviceId,
                deviceName: req.deviceName,
                deviceModel: req.deviceModel,
                platform: req.platform,
                certFingerprint: req.certFingerprint,
                certPem: req.certPem,
                lastKnownIp: sourceIp,
                wsPort: UInt16(clamping: req.wsPort),
                filePort: UInt16(clamping: req.filePort),
                pairedAt: now,
                lastConnectedAt: now
            )
            trustStore.upsertPairedDevice(record, replaceMatchingModelName: req.replaceExisting)

            return PairResponsePayload(
                accepted: true,
                deviceId: localDeviceId,
                deviceName: localDeviceName,
                deviceModel: Self.macModelIdentifier(),
                platform: "macos",
                certFingerprint: localCertFingerprint,
                certPem: localCertPem,
                wsPort: Int(wsPort),
                filePort: Int(filePort),
                reason: nil
            )
        }

        if req.pairingToken == "nearby-1tap" {
            pendingOneTapRequest = PendingOneTapPairRequest(
                deviceId: req.deviceId,
                deviceName: req.deviceName,
                deviceModel: req.deviceModel,
                certFingerprint: req.certFingerprint,
                certPem: req.certPem,
                sourceIp: sourceIp,
                wsPort: UInt16(clamping: req.wsPort),
                filePort: UInt16(clamping: req.filePort),
                replaceExisting: req.replaceExisting
            )
            return nil
        }

        return PairResponsePayload(
            accepted: false,
            deviceId: localDeviceId,
            deviceName: localDeviceName,
            deviceModel: Self.macModelIdentifier(),
            platform: "macos",
            certFingerprint: localCertFingerprint,
            certPem: localCertPem,
            wsPort: Int(wsPort),
            filePort: Int(filePort),
            reason: "Pairing token invalid or expired"
        )
    }

    public func approvePendingOneTapRequest() -> PairResponsePayload? {
        guard let pending = pendingOneTapRequest else { return nil }
        pendingOneTapRequest = nil

        let record = PairedDeviceRecord(
            deviceId: pending.deviceId,
            deviceName: pending.deviceName,
            deviceModel: pending.deviceModel,
            platform: "android",
            certFingerprint: pending.certFingerprint,
            certPem: pending.certPem,
            lastKnownIp: pending.sourceIp,
            wsPort: pending.wsPort,
            filePort: pending.filePort,
            pairedAt: Date(),
            lastConnectedAt: Date()
        )
        trustStore.upsertPairedDevice(record, replaceMatchingModelName: pending.replaceExisting)

        return PairResponsePayload(
            accepted: true,
            deviceId: localDeviceId,
            deviceName: localDeviceName,
            deviceModel: Self.macModelIdentifier(),
            platform: "macos",
            certFingerprint: localCertFingerprint,
            certPem: localCertPem,
            wsPort: Int(wsPort),
            filePort: Int(filePort),
            reason: nil
        )
    }

    public func rejectPendingOneTapRequest() -> PairResponsePayload? {
        guard pendingOneTapRequest != nil else { return nil }
        pendingOneTapRequest = nil
        return PairResponsePayload(
            accepted: false,
            deviceId: localDeviceId,
            deviceName: localDeviceName,
            deviceModel: Self.macModelIdentifier(),
            platform: "macos",
            certFingerprint: localCertFingerprint,
            certPem: localCertPem,
            wsPort: Int(wsPort),
            filePort: Int(filePort),
            reason: "Rejected by user on Mac"
        )
    }

    // MARK: - Sharp QR Rendering (Error Correction Level M for low module density & <300ms lock)

    public func generateCrispQRImage(from text: String, targetPixelSize: CGFloat) -> NSImage? {
        guard let data = text.data(using: .utf8) else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = data
        filter.correctionLevel = "M"

        guard let outputImage = filter.outputImage else { return nil }
        let extent = outputImage.extent.integral
        guard extent.width > 0, extent.height > 0 else { return nil }

        let scale = max(1.0, floor(targetPixelSize / extent.width))
        let scaled = outputImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cgImage = ciContext.createCGImage(scaled, from: scaled.extent) else { return nil }

        let nsImage = NSImage(size: NSSize(width: scaled.extent.width, height: scaled.extent.height))
        nsImage.lockFocus()
        NSGraphicsContext.current?.imageInterpolation = .none
        NSImage(cgImage: cgImage, size: nsImage.size).draw(in: NSRect(origin: .zero, size: nsImage.size))
        nsImage.unlockFocus()
        return nsImage
    }

    // MARK: - mDNS & UDP Nearby 1-Tap Advertising

    private func startMdnsAdvertisement() {
        guard mdnsListener == nil else { return }
        do {
            let params = NWParameters.tcp
            let listener = try NWListener(using: params)
            var txt = NWTXTRecord()
            txt["v"] = "\(DroidLinkPorts.protocolVersion)"
            txt["id"] = localDeviceId
            txt["p"] = "\(wsPort)"
            txt["fp"] = String(localCertFingerprint.prefix(16))
            listener.service = NWListener.Service(
                name: localDeviceName,
                type: DroidLinkPorts.mdnsServiceType,
                domain: "local.",
                txtRecord: txt
            )
            listener.start(queue: DispatchQueue(label: "com.droidlink.mdns.advertise"))
            mdnsListener = listener
        } catch {
            NSLog("[DroidLink][Pairing] mDNS advertise error: \(error.localizedDescription)")
        }
    }

    private func startNearbyBeacon() {
        beaconTask?.cancel()
        beaconTask = Task.detached(priority: .utility) { [weak self] in
            let sock = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
            guard sock >= 0 else { return }
            defer { close(sock) }

            var broadcastEnable: Int32 = 1
            setsockopt(sock, SOL_SOCKET, SO_BROADCAST, &broadcastEnable, socklen_t(MemoryLayout<Int32>.size))

            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = DroidLinkPorts.discoveryUdpPort.bigEndian
            addr.sin_addr.s_addr = INADDR_BROADCAST

            while !Task.isCancelled {
                guard let self else { break }
                let packet = await MainActor.run {
                    NearbyBeaconPacket(
                        v: DroidLinkPorts.protocolVersion,
                        deviceId: self.localDeviceId,
                        deviceName: self.localDeviceName,
                        platform: "macos",
                        ips: self.localHostIps.isEmpty ? Self.discoverLocalIPv4Addresses() : self.localHostIps,
                        wsPort: Int(self.wsPort),
                        certFingerprint: self.localCertFingerprint,
                        pairingToken: self.isPairingWindowOpen ? self.activePairingToken : nil,
                        pairingOpen: self.isPairingWindowOpen
                    )
                }

                if let data = try? ProtocolCodec.encoder.encode(packet) {
                    data.withUnsafeBytes { rawBuf in
                        if let base = rawBuf.baseAddress {
                            withUnsafePointer(to: &addr) { ptr in
                                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockAddrPtr in
                                    _ = sendto(sock, base, data.count, 0, sockAddrPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
                                }
                            }
                        }
                    }
                }
                try? await Task.sleep(nanoseconds: 1_200_000_000)
            }
        }
    }

    private func stopNearbyBeacon() {
        beaconTask?.cancel()
        beaconTask = nil
    }

    // MARK: - Network Interface Helpers

    public nonisolated static func discoverLocalIPv4Addresses() -> [String] {
        var results: [String] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else { return results }
        defer { freeifaddrs(ifaddr) }

        var ptr: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let current = ptr {
            let flags = Int32(current.pointee.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isRunning = (flags & IFF_RUNNING) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0

            if isUp && isRunning && !isLoopback,
               let sa = current.pointee.ifa_addr,
               sa.pointee.sa_family == UInt8(AF_INET) {
                var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(sa, socklen_t(sa.pointee.sa_len), &hostname, socklen_t(hostname.count), nil, 0, NI_NUMERICHOST) == 0 {
                    let ip = String(cString: hostname)
                    let ifName = String(cString: current.pointee.ifa_name)
                    if !ip.hasPrefix("169.254.") {
                        if ifName == "en0" {
                            results.insert(ip, at: 0)
                        } else if !results.contains(ip) {
                            results.append(ip)
                        }
                    }
                }
            }
            ptr = current.pointee.ifa_next
        }
        return results
    }

    private static func macModelIdentifier() -> String {
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        var model = [CChar](repeating: 0, count: max(size, 1))
        sysctlbyname("hw.model", &model, &size, nil, 0)
        return String(cString: model)
    }
}

// MARK: - Pure White 24pt Quiet-Zone QR Pairing Card (SwiftUI)

public struct QRPairingCardView: View {
    @ObservedObject private var controller: QRPairingController
    private let onOneTapDecision: ((PairResponsePayload) -> Void)?

    public init(
        controller: QRPairingController,
        onOneTapDecision: ((PairResponsePayload) -> Void)? = nil
    ) {
        self.controller = controller
        self.onOneTapDecision = onOneTapDecision
    }

    public var body: some View {
        VStack(spacing: 16) {
            Text("Pair Android Device")
                .font(.title2.bold())

            Text("Scan with DroidLink on Android for sub-second pairing, or tap \"\(controller.localDeviceName)\" in Nearby Devices.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 320)

            // Pure white 24pt quiet-zone card (forces light appearance regardless of macOS Dark Mode)
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color.white)
                    .shadow(color: Color.black.opacity(0.18), radius: 10, x: 0, y: 4)

                if let image = controller.qrImage {
                    Image(nsImage: image)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 224, height: 224)
                        .padding(24) // Exact 24pt pure-white quiet zone
                } else {
                    ProgressView()
                        .frame(width: 224, height: 224)
                        .padding(24)
                }
            }
            .fixedSize()
            .environment(\.colorScheme, .light)

            HStack(spacing: 12) {
                Label(controller.localHostIps.first ?? "Searching LAN…", systemImage: "wifi")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)

                Button("Refresh QR") {
                    controller.rotatePairingToken()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            if let pending = controller.pendingOneTapRequest {
                VStack(spacing: 8) {
                    Text("Nearby 1-Tap Pair Request")
                        .font(.headline)
                    Text("\(pending.deviceName) (\(pending.deviceModel)) wants to pair.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack {
                        Button("Decline", role: .cancel) {
                            if let resp = controller.rejectPendingOneTapRequest() {
                                onOneTapDecision?(resp)
                            }
                        }
                        Button("Approve & Pin") {
                            if let resp = controller.approvePendingOneTapRequest() {
                                onOneTapDecision?(resp)
                            }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 12).fill(Color.accentColor.opacity(0.1)))
            }
        }
        .padding(24)
        .onAppear {
            controller.openPairingWindow()
        }
        .onDisappear {
            controller.closePairingWindow()
        }
    }
}
