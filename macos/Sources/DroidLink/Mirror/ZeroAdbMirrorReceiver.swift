import AVFoundation
import AppKit
import Combine
import CoreImage
import CoreMedia
import CoreVideo
import DroidLinkCore
import Foundation
import Network
import Security
import VideoToolbox

public enum MirrorFrameHeader: Equatable, Sendable {
    case video(width: Int, height: Int, rotationDegrees: Int, flags: UInt8, targetFps: Int, ptsUs: Int64, payloadLength: Int)
    case audio(sampleRate: Int, channels: Int, flags: UInt16, ptsUs: Int64, payloadLength: Int)
}

/// Zero-ADB Pro Hardware-Accelerated Screen Mirror Receiver on macOS.
/// - Listens on port 47925 over mutual-TLS 1.3 with X.509 Keychain pinning.
/// - Zero-copy AVCC `CMSampleBuffer` direct enqueue to Metal-backed `AVSampleBufferDisplayLayer` (60/120 Hz ProMotion VSync).
/// - Demultiplexes `"DLA3"` Android 10+ internal 48 kHz stereo PCM audio into `AVAudioEngine` with unity-gain + `tanh` soft-limiter.
/// - Relays mouse/touch/drag/scroll/keyboard/navigation and live FPS/bitrate/audio config back to Android.
@MainActor
public final class ZeroAdbMirrorReceiver: ObservableObject, DroidLinkFeatureModule {
    nonisolated public static let frameMagicDLM3: UInt32 = 0x444C4D33 // "DLM3" H.264 video
    nonisolated public static let frameMagicDLA3: UInt32 = 0x444C4133 // "DLA3" 48kHz stereo PCM16 internal audio

    /// Parses a 24-byte big-endian DLM3/DLA3 frame header matching Android `ScreenMirrorService` byte-for-byte.
    nonisolated public static func parseFrameHeader(_ hdr: Data) -> MirrorFrameHeader? {
        guard hdr.count == 24 else { return nil }
        let magic = hdr.subdata(in: 0..<4).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).bigEndian }
        if magic == frameMagicDLM3 {
            let width = Int(hdr.subdata(in: 4..<6).withUnsafeBytes { $0.loadUnaligned(as: UInt16.self).bigEndian })
            let height = Int(hdr.subdata(in: 6..<8).withUnsafeBytes { $0.loadUnaligned(as: UInt16.self).bigEndian })
            let rotDeg = Int(hdr[8] & 0x03) * 90
            let flags = hdr[9]
            let targetFps = Int(hdr.subdata(in: 10..<12).withUnsafeBytes { $0.loadUnaligned(as: UInt16.self).bigEndian })
            let ptsUs = hdr.subdata(in: 12..<20).withUnsafeBytes { $0.loadUnaligned(as: Int64.self).bigEndian }
            let payloadLen = Int(hdr.subdata(in: 20..<24).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).bigEndian })
            guard payloadLen > 0, payloadLen <= 8 * 1024 * 1024 else { return nil }
            return .video(
                width: width,
                height: height,
                rotationDegrees: rotDeg,
                flags: flags,
                targetFps: targetFps,
                ptsUs: ptsUs,
                payloadLength: payloadLen
            )
        } else if magic == frameMagicDLA3 {
            let sampleRate = Int(hdr.subdata(in: 4..<8).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).bigEndian })
            let channels = Int(hdr.subdata(in: 8..<10).withUnsafeBytes { $0.loadUnaligned(as: UInt16.self).bigEndian })
            let flags = hdr.subdata(in: 10..<12).withUnsafeBytes { $0.loadUnaligned(as: UInt16.self).bigEndian }
            let ptsUs = hdr.subdata(in: 12..<20).withUnsafeBytes { $0.loadUnaligned(as: Int64.self).bigEndian }
            let payloadLen = Int(hdr.subdata(in: 20..<24).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).bigEndian })
            guard payloadLen > 0, payloadLen <= 256 * 1024 else { return nil }
            return .audio(
                sampleRate: sampleRate,
                channels: channels,
                flags: flags,
                ptsUs: ptsUs,
                payloadLength: payloadLen
            )
        }
        return nil
    }

    @Published public private(set) var isListening: Bool = false
    @Published public private(set) var isStreaming: Bool = false {
        didSet {
            if oldValue != isStreaming {
                onStreamingStateChanged?(isStreaming)
            }
        }
    }
    @Published public private(set) var hasReceivedVideoFrame: Bool = false
    @Published public private(set) var hasRenderedZeroCopyFrame: Bool = false
    @Published public private(set) var latestFrame: CGImage?
    @Published public private(set) var frameWidth: Int = 0
    @Published public private(set) var frameHeight: Int = 0
    @Published public private(set) var rotationDegrees: Int = 0
    @Published public private(set) var fps: Double = 0
    @Published public var targetFps: Int = 60
    @Published public var bitrateBps: Int = 8_000_000
    @Published public var includeAudio: Bool = true
    @Published public private(set) var audioActive: Bool = false
    @Published public var isAudioMuted: Bool = false {
        didSet { audioPlayer.setMuted(isAudioMuted) }
    }
    @Published public var audioVolume: Float = 1.0 {
        didSet { audioPlayer.setVolume(audioVolume) }
    }
    @Published public private(set) var accessibilityReady: Bool = false
    @Published public private(set) var accessibilityWarning: String?
    @Published public private(set) var statusMessage: String = "Ready — Zero-ADB Pro mTLS 1.3"
    @Published public private(set) var peerDeviceId: String?
    /// `[FEAT-18]` Privacy Shield blackout/blur state for sensitive screen mirroring sessions.
    @Published public var privacyBlackoutActive: Bool = false
    @Published public var privacyBlurActive: Bool = false
    public var onPrivacyBlackoutToggle: ((Bool) -> Void)?
    /// `[FEAT-20]` Notifies Smart Bandwidth QoS when live mirror streaming starts or stops.
    public var onStreamingStateChanged: ((Bool) -> Void)?
    /// Supplies the reachable Mac LAN IP (matching peer subnet) or `"127.0.0.1"` over USB.
    public var localHostForPeerProvider: (() -> String?)?

    public let handledTypes: Set<MessageType> = [.mirrorStatus, .mirrorStop]

    private weak var router: DroidLinkTransportRouter?
    private let keychain: DroidLinkKeychain
    private let streamPort: UInt16
    private let networkQueue = DispatchQueue(label: "com.droidlink.mirror.mtls", qos: .userInteractive)
    private var listener: NWListener?
    private var listenerGeneration: Int = 0
    private var activeConnection: NWConnection?
    private var connectionGeneration: Int = 0
    private let videoAssembler = MirrorAvccSampleBufferAssembler()
    private let fallbackDecoder = MirrorH264HardwareDecoder()
    private let audioPlayer = MirrorInternalAudioPlayer()
    private nonisolated(unsafe) let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private let customServerStarter: (@MainActor () async -> Bool)?

    private let displayLayerLock = NSLock()
    private nonisolated(unsafe) weak var displayLayer: AVSampleBufferDisplayLayer?

    private var frameCounter = 0
    private var fpsWindowStart = Date()

    public init(
        router: DroidLinkTransportRouter? = nil,
        keychain: DroidLinkKeychain = .shared,
        streamPort: UInt16 = DroidLinkPorts.mirrorStreamPort,
        customServerStarter: (@MainActor () async -> Bool)? = nil
    ) {
        self.router = router
        self.keychain = keychain
        self.streamPort = streamPort
        self.customServerStarter = customServerStarter
    }

    public func attach(router: DroidLinkTransportRouter) {
        self.router = router
    }

    /// Attaches a Metal-backed `AVSampleBufferDisplayLayer` for zero-copy 60/120 Hz hardware rendering.
    /// Requests a fresh H.264 keyframe once whenever a new layer attaches during an active/connecting stream.
    public func attachDisplayLayer(_ layer: AVSampleBufferDisplayLayer?) {
        displayLayerLock.lock()
        let changed = (displayLayer !== layer)
        displayLayer = layer
        displayLayerLock.unlock()
        if let layer, changed {
            layer.flush()
            if isStreaming || activeConnection != nil {
                requestKeyFrame()
            }
        }
    }

    private func hasAttachedDisplayLayer() -> Bool {
        displayLayerLock.lock()
        let attached = displayLayer != nil
        displayLayerLock.unlock()
        return attached
    }

    /// Toggles Mirroring Privacy Shield blackout overlay and notifies `PrivacyShieldManager`.
    public func togglePrivacyBlackout() {
        let next = !privacyBlackoutActive
        privacyBlackoutActive = next
        privacyBlurActive = next
        onPrivacyBlackoutToggle?(next)
    }

    /// Applies Privacy Shield blackout/blur state pushed by `PrivacyShieldManager` or peer.
    public func applyPrivacyShield(blackout: Bool, blur: Bool) {
        privacyBlackoutActive = blackout
        privacyBlurActive = blur
    }

    public func startMirrorSession(
        deviceId: String? = nil,
        maxWidth: Int = 1080,
        maxHeight: Int = 2400,
        fps: Int? = nil,
        bitrateBps: Int? = nil,
        includeAudio: Bool? = nil
    ) {
        guard let router else {
            statusMessage = "Connect your Android phone first"
            return
        }
        self.peerDeviceId = deviceId
        let chosenFps = fps ?? self.targetFps
        let chosenBitrate = bitrateBps ?? (chosenFps >= 90 ? 16_000_000 : 8_000_000)
        let chosenAudio = includeAudio ?? self.includeAudio
        self.targetFps = chosenFps
        self.bitrateBps = chosenBitrate
        self.includeAudio = chosenAudio
        self.accessibilityWarning = nil

        statusMessage = "Starting encrypted mirror receiver on :\(streamPort)…"
        let resolvedHost = localHostForPeerProvider?()
        let activePort = Int(streamPort)
        Task { @MainActor [weak self] in
            guard let self else { return }
            let ready = await self.ensureServerListening(timeoutSeconds: 3.0)
            guard ready else {
                if self.statusMessage.hasPrefix("Starting") {
                    self.statusMessage = "Mirror receiver on port \(activePort) failed to start"
                }
                return
            }
            self.statusMessage = "Waiting for Android screen capture approval…"
            do {
                try await router.send(
                    type: .mirrorStart,
                    payload: MirrorStartPayload(
                        streamPort: activePort,
                        maxWidth: maxWidth,
                        maxHeight: maxHeight,
                        fps: chosenFps,
                        bitrateBps: chosenBitrate,
                        includeAudio: chosenAudio,
                        targetHost: resolvedHost
                    ),
                    toDeviceId: deviceId
                )
            } catch {
                self.statusMessage = "Connect your Android phone first (\(error.localizedDescription))"
            }
        }
    }

    public func stopMirrorSession(notifyPeer: Bool = true) {
        let target = peerDeviceId
        activeConnection?.cancel()
        activeConnection = nil
        isStreaming = false
        hasReceivedVideoFrame = false
        hasRenderedZeroCopyFrame = false
        latestFrame = nil
        accessibilityWarning = nil
        audioActive = false
        fps = 0
        statusMessage = "Stopped"
        videoAssembler.reset()
        fallbackDecoder.reset()
        audioPlayer.stop()
        flushAttachedDisplayLayer()
        if notifyPeer {
            Task {
                try? await router?.send(
                    type: .mirrorStop,
                    payload: MirrorStopPayload(reason: "Stopped on Mac"),
                    toDeviceId: target
                )
            }
        }
    }

    public func setTargetFps(_ newFps: Int) {
        let clamped = newFps >= 90 ? 120 : 60
        targetFps = clamped
        bitrateBps = clamped >= 90 ? 16_000_000 : 8_000_000
        sendMirrorConfig(fps: clamped, bitrateBps: bitrateBps, includeAudio: nil, requestKeyFrame: true)
    }

    public func setIncludeAudio(_ enabled: Bool) {
        includeAudio = enabled
        if !enabled {
            audioPlayer.stop()
            audioActive = false
        }
        sendMirrorConfig(fps: nil, bitrateBps: nil, includeAudio: enabled, requestKeyFrame: false)
    }

    public func requestKeyFrame() {
        sendMirrorConfig(fps: nil, bitrateBps: nil, includeAudio: nil, requestKeyFrame: true)
    }

    public func sendMirrorConfig(
        fps: Int? = nil,
        bitrateBps: Int? = nil,
        includeAudio: Bool? = nil,
        requestKeyFrame: Bool = false,
        scaleMode: String? = nil,
        rotationOverrideDeg: Int? = nil
    ) {
        let target = peerDeviceId
        Task {
            try? await router?.send(
                type: .mirrorConfig,
                payload: MirrorConfigPayload(
                    bitrateBps: bitrateBps,
                    fps: fps,
                    requestKeyFrame: requestKeyFrame,
                    includeAudio: includeAudio,
                    scaleMode: scaleMode,
                    rotationOverrideDeg: rotationOverrideDeg
                ),
                toDeviceId: target
            )
        }
    }

    public func notifyMirrorFileDrop(urls: [URL], normPoint: CGPoint = CGPoint(x: 0.5, y: 0.5)) {
        let names = urls.map { $0.lastPathComponent }
        let total = urls.reduce(Int64(0)) { acc, url in
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            return acc + Int64(size)
        }
        let target = peerDeviceId
        Task {
            try? await router?.send(
                type: .mirrorFileDrop,
                payload: MirrorFileDropPayload(
                    fileNames: names,
                    totalBytes: total,
                    normX: Double(normPoint.x),
                    normY: Double(normPoint.y)
                ),
                toDeviceId: target
            )
        }
    }

    public func sendInput(_ input: MirrorInputPayload) {
        let target = peerDeviceId
        Task {
            try? await router?.send(
                type: .mirrorInput,
                payload: input,
                toDeviceId: target
            )
        }
    }

    public func startServerIfNeeded() {
        guard listener == nil else { return }
        guard let identityInfo = try? keychain.ensureIdentity(),
              let secIdentity = sec_identity_create(identityInfo.secIdentity),
              let nwPort = NWEndpoint.Port(rawValue: streamPort) else {
            isListening = false
            statusMessage = "Failed to initialize mTLS 1.3 identity for mirroring"
            return
        }

        let tls = DroidLinkSessionManager.makeTLSParameters(secIdentity: secIdentity, peerCertBox: nil, isServer: true)
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let params = NWParameters(tls: tls, tcp: tcp)
        params.allowLocalEndpointReuse = true

        guard let nwListener = try? NWListener(using: params, on: nwPort) else {
            isListening = false
            statusMessage = "Port \(streamPort) unavailable"
            return
        }

        listenerGeneration &+= 1
        let generation = listenerGeneration
        nwListener.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                guard let self, self.listenerGeneration == generation else { return }
                switch state {
                case .ready:
                    self.isListening = true
                case .failed(let err):
                    self.isListening = false
                    self.listener?.cancel()
                    self.listener = nil
                    self.statusMessage = "Mirror listener failed: \(err.localizedDescription)"
                case .cancelled:
                    self.isListening = false
                    self.listener = nil
                default:
                    break
                }
            }
        }

        nwListener.newConnectionHandler = { [weak self] conn in
            Task { @MainActor [weak self] in
                self?.acceptEncryptedMirrorConnection(conn)
            }
        }

        listener = nwListener
        nwListener.start(queue: networkQueue)
    }

    /// Starts the mTLS 1.3 mirror listener and awaits `.ready` strictly before signaling Android.
    public func ensureServerListening(timeoutSeconds: Double = 3.0) async -> Bool {
        if let customServerStarter {
            let ok = await customServerStarter()
            isListening = ok
            return ok
        }
        startServerIfNeeded()
        if isListening { return true }
        let deadline = Date().addingTimeInterval(max(0.2, timeoutSeconds))
        while Date() < deadline && !isListening && listener != nil {
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        return isListening
    }

    public func stopServer() {
        stopMirrorSession(notifyPeer: false)
        listenerGeneration &+= 1
        listener?.cancel()
        listener = nil
        isListening = false
    }

    public func handle(envelope: RawWireEnvelope) async {
        switch envelope.type {
        case .mirrorStatus:
            guard let st = try? envelope.decodePayload(MirrorStatusPayload.self) else { return }
            peerDeviceId = envelope.deviceId
            accessibilityReady = st.accessibilityReady
            audioActive = st.audioActive
            if st.targetFps > 0 { targetFps = st.targetFps }
            if st.bitrateBps > 0 { bitrateBps = st.bitrateBps }
            if st.width > 0 { frameWidth = st.width }
            if st.height > 0 { frameHeight = st.height }
            rotationDegrees = st.rotationDegrees
            if st.accessibilityReady {
                accessibilityWarning = nil
            } else {
                let msgLower = st.message?.lowercased() ?? ""
                if st.active || msgLower.contains("accessibility") {
                    accessibilityWarning = st.message?.isEmpty == false
                        ? st.message
                        : "Enable DroidLink Accessibility Service on Android for touch & keyboard control."
                }
            }
            if st.active {
                statusMessage = st.audioActive ? "Live · Metal VSync + Audio" : "Live · Metal VSync mTLS 1.3"
            } else if let msg = st.message, !msg.isEmpty {
                statusMessage = msg
            }
        case .mirrorStop:
            stopMirrorSession(notifyPeer: false)
        default:
            break
        }
    }

    // MARK: - Encrypted Video + Audio Multiplexed Frame Receiver

    private func acceptEncryptedMirrorConnection(_ conn: NWConnection) {
        activeConnection?.cancel()
        activeConnection = conn
        connectionGeneration &+= 1
        let connGen = connectionGeneration
        videoAssembler.reset()
        fallbackDecoder.reset()
        audioPlayer.stop()
        flushAttachedDisplayLayer()

        conn.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                // Fail-closed: enforce pinned peer certificate check against Keychain trusted devices.
                guard let secMeta = conn.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata else {
                    conn.cancel()
                    Task { @MainActor [weak self] in
                        self?.statusMessage = "Rejected mirror connection without mTLS metadata"
                    }
                    return
                }
                var trustedPeer = false
                sec_protocol_metadata_access_peer_certificate_chain(secMeta.securityProtocolMetadata) { cert in
                    if !trustedPeer {
                        let secCert = sec_certificate_copy_ref(cert).takeRetainedValue()
                        let der = SecCertificateCopyData(secCert) as Data
                        let fp = DroidLinkCrypto.sha256Hex(der, uppercase: true)
                        if self.keychain.isTrusted(fingerprint: fp) != nil {
                            trustedPeer = true
                        }
                    }
                }
                if !trustedPeer {
                    conn.cancel()
                    Task { @MainActor [weak self] in
                        self?.statusMessage = "Rejected untrusted mirror peer certificate"
                    }
                    return
                }
                Task { @MainActor [weak self] in
                    guard let self, self.connectionGeneration == connGen else { return }
                    self.statusMessage = "Connected · Waiting for video stream…"
                    if self.hasAttachedDisplayLayer() {
                        self.requestKeyFrame()
                    }
                }
                self.readNextFrameHeader(from: conn)
            case .failed, .cancelled:
                Task { @MainActor [weak self] in
                    guard let self, self.connectionGeneration == connGen else { return }
                    self.activeConnection = nil
                    self.isStreaming = false
                    self.audioActive = false
                    self.fps = 0
                    self.audioPlayer.stop()
                }
            default:
                break
            }
        }
        conn.start(queue: networkQueue)
    }

    private nonisolated func flushAttachedDisplayLayer() {
        displayLayerLock.lock()
        let layer = displayLayer
        displayLayerLock.unlock()
        guard let layer else { return }
        DispatchQueue.main.async {
            layer.flushAndRemoveImage()
        }
    }

    private nonisolated func enqueueSampleBuffer(_ sampleBuffer: CMSampleBuffer, formatChanged: Bool) -> Bool {
        displayLayerLock.lock()
        let layer = displayLayer
        displayLayerLock.unlock()
        guard let layer else { return false }

        if formatChanged || layer.status == .failed {
            layer.flush()
        }
        layer.enqueue(sampleBuffer)
        return true
    }

    private nonisolated func readNextFrameHeader(from conn: NWConnection) {
        conn.receive(minimumIncompleteLength: 24, maximumLength: 24) { [weak self] data, _, isComplete, error in
            guard let self, error == nil, let hdr = data, let parsed = Self.parseFrameHeader(hdr) else {
                conn.cancel()
                return
            }

            switch parsed {
            case .video(let width, let height, let rotDeg, _, _, let ptsUs, let payloadLen):
                self.readExactPayload(from: conn, remaining: payloadLen, acc: Data(capacity: payloadLen)) { payload in
                    guard let payload else {
                        conn.cancel()
                        return
                    }
                    self.handleVideoFrame(payload: payload, width: width, height: height, rotDeg: rotDeg, ptsUs: ptsUs)
                    if !isComplete {
                        self.readNextFrameHeader(from: conn)
                    }
                }

            case .audio(let sampleRate, let channels, _, _, let payloadLen):
                self.readExactPayload(from: conn, remaining: payloadLen, acc: Data(capacity: payloadLen)) { payload in
                    guard let payload else {
                        conn.cancel()
                        return
                    }
                    self.audioPlayer.enqueuePcm16(payload, sampleRate: Double(sampleRate), channels: channels)
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        if !self.audioActive { self.audioActive = true }
                    }
                    if !isComplete {
                        self.readNextFrameHeader(from: conn)
                    }
                }
            }
        }
    }

    private nonisolated func handleVideoFrame(
        payload: Data,
        width: Int,
        height: Int,
        rotDeg: Int,
        ptsUs: Int64
    ) {
        let assembled = videoAssembler.assembleSampleBuffers(fromAnnexB: payload, ptsUs: ptsUs)
        var renderedZeroCopy = false
        for (sb, formatChanged) in assembled {
            if enqueueSampleBuffer(sb, formatChanged: formatChanged) {
                renderedZeroCopy = true
            }
        }

        if renderedZeroCopy {
            Task { @MainActor in
                self.hasReceivedVideoFrame = true
                self.hasRenderedZeroCopyFrame = true
                self.latestFrame = nil
                if width > 0 { self.frameWidth = width }
                if height > 0 { self.frameHeight = height }
                self.rotationDegrees = rotDeg
                self.isStreaming = true
                self.recordFrameTick()
            }
        } else {
            // Fallback to VideoToolbox CGImage path if no AVSampleBufferDisplayLayer is attached yet
            fallbackDecoder.decodeAnnexB(payload, ptsUs: ptsUs) { [weak self] pixelBuffer in
                guard let self else { return }
                let ci = CIImage(cvPixelBuffer: pixelBuffer)
                let rect = CGRect(x: 0, y: 0, width: CVPixelBufferGetWidth(pixelBuffer), height: CVPixelBufferGetHeight(pixelBuffer))
                guard let cg = self.ciContext.createCGImage(ci, from: rect) else { return }
                Task { @MainActor in
                    self.latestFrame = cg
                    self.hasReceivedVideoFrame = true
                    if width > 0 { self.frameWidth = width }
                    if height > 0 { self.frameHeight = height }
                    self.rotationDegrees = rotDeg
                    self.isStreaming = true
                    self.recordFrameTick()
                }
            }
        }
    }

    private func recordFrameTick() {
        frameCounter += 1
        let now = Date()
        let dt = now.timeIntervalSince(fpsWindowStart)
        if dt >= 1.0 {
            fps = Double(frameCounter) / dt
            frameCounter = 0
            fpsWindowStart = now
        }
    }

    private nonisolated func readExactPayload(
        from conn: NWConnection,
        remaining: Int,
        acc: Data,
        completion: @escaping (Data?) -> Void
    ) {
        if remaining == 0 {
            completion(acc)
            return
        }
        conn.receive(minimumIncompleteLength: 1, maximumLength: remaining) { [weak self] data, _, isComplete, error in
            guard let self, error == nil, let chunk = data, !chunk.isEmpty else {
                completion(nil)
                return
            }
            var next = acc
            next.append(chunk)
            let left = remaining - chunk.count
            if left == 0 {
                completion(next)
            } else if isComplete {
                completion(nil)
            } else {
                self.readExactPayload(from: conn, remaining: left, acc: next, completion: completion)
            }
        }
    }
}

// MARK: - Zero-Copy AVCC CMSampleBuffer Assembler for AVSampleBufferDisplayLayer

private final class MirrorAvccSampleBufferAssembler: @unchecked Sendable {
    private let lock = NSLock()
    private var sps: Data?
    private var pps: Data?
    private var formatDesc: CMVideoFormatDescription?
    private var pendingFormatChanged = false

    func reset() {
        lock.lock()
        sps = nil
        pps = nil
        formatDesc = nil
        pendingFormatChanged = true
        lock.unlock()
    }

    func assembleSampleBuffers(fromAnnexB data: Data, ptsUs: Int64) -> [(CMSampleBuffer, Bool)] {
        let nalUnits = splitAnnexBNALUs(data)
        var videoNalus: [Data] = []

        lock.lock()
        for nalu in nalUnits {
            guard let firstByte = nalu.first else { continue }
            let nalType = firstByte & 0x1F
            switch nalType {
            case 7:
                if sps != nalu {
                    sps = nalu
                    rebuildFormatDescriptionLocked()
                }
            case 8:
                if pps != nalu {
                    pps = nalu
                    rebuildFormatDescriptionLocked()
                }
            case 1, 5:
                videoNalus.append(nalu)
            default:
                break
            }
        }
        let curDesc = formatDesc
        let didFormatChange = pendingFormatChanged
        if !videoNalus.isEmpty {
            pendingFormatChanged = false
        }
        lock.unlock()

        guard let curDesc, !videoNalus.isEmpty else { return [] }

        var avcc = Data()
        for nalu in videoNalus {
            var lenBE = UInt32(nalu.count).bigEndian
            withUnsafeBytes(of: &lenBE) { avcc.append(contentsOf: $0) }
            avcc.append(nalu)
        }

        guard let sb = createDisplaySampleBuffer(avcc: avcc, formatDesc: curDesc, ptsUs: ptsUs) else {
            return []
        }
        return [(sb, didFormatChange)]
    }

    private func rebuildFormatDescriptionLocked() {
        guard let sps, let pps else { return }
        var newDesc: CMVideoFormatDescription?
        let status: OSStatus = sps.withUnsafeBytes { spsRaw in
            pps.withUnsafeBytes { ppsRaw in
                guard let spsPtr = spsRaw.bindMemory(to: UInt8.self).baseAddress,
                      let ppsPtr = ppsRaw.bindMemory(to: UInt8.self).baseAddress else { return -1 }
                let pointers: [UnsafePointer<UInt8>] = [spsPtr, ppsPtr]
                let sizes: [Int] = [sps.count, pps.count]
                return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: kCFAllocatorDefault,
                    parameterSetCount: 2,
                    parameterSetPointers: pointers,
                    parameterSetSizes: sizes,
                    nalUnitHeaderLength: 4,
                    formatDescriptionOut: &newDesc
                )
            }
        }
        if status == noErr, let desc = newDesc {
            formatDesc = desc
            pendingFormatChanged = true
        }
    }

    private func createDisplaySampleBuffer(avcc: Data, formatDesc: CMVideoFormatDescription, ptsUs: Int64) -> CMSampleBuffer? {
        let byteCount = avcc.count
        var blockBuffer: CMBlockBuffer?
        let status = avcc.withUnsafeBytes { raw -> OSStatus in
            guard let base = raw.baseAddress else { return -1 }
            var buf: CMBlockBuffer?
            let s1 = CMBlockBufferCreateWithMemoryBlock(
                allocator: kCFAllocatorDefault,
                memoryBlock: nil,
                blockLength: byteCount,
                blockAllocator: kCFAllocatorDefault,
                customBlockSource: nil,
                offsetToData: 0,
                dataLength: byteCount,
                flags: 0,
                blockBufferOut: &buf
            )
            guard s1 == kCMBlockBufferNoErr, let b = buf else { return s1 }
            let s2 = CMBlockBufferReplaceDataBytes(
                with: base,
                blockBuffer: b,
                offsetIntoDestination: 0,
                dataLength: byteCount
            )
            blockBuffer = b
            return s2
        }
        guard status == kCMBlockBufferNoErr, let blockBuffer else { return nil }

        var sampleBuffer: CMSampleBuffer?
        var sampleSize = avcc.count
        var timing = CMSampleTimingInfo(
            duration: .invalid,
            presentationTimeStamp: CMTime(value: ptsUs, timescale: 1_000_000),
            decodeTimeStamp: .invalid
        )
        let sbStatus = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: blockBuffer,
            formatDescription: formatDesc,
            sampleCount: 1,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &sampleSize,
            sampleBufferOut: &sampleBuffer
        )
        guard sbStatus == noErr, let sb = sampleBuffer else { return nil }

        // Display immediately on next ProMotion VSync for lowest end-to-end mirror latency
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: true) {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(
                dict,
                Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
            )
        }
        return sb
    }
}

// MARK: - Internal Audio Sync Player (48 kHz Stereo PCM16 + Unity-Gain Tanh Soft-Limiter)

private final class MirrorInternalAudioPlayer: @unchecked Sendable {
    private let lock = NSLock()
    private var engine: AVAudioEngine?
    private var playerNode: AVAudioPlayerNode?
    private var format: AVAudioFormat?
    private var isMuted: Bool = false
    private var volume: Float = 1.0
    private var scheduledBuffers: Int = 0
    private let maxQueuedBuffers: Int = 8

    func setMuted(_ muted: Bool) {
        lock.lock()
        isMuted = muted
        playerNode?.volume = muted ? 0.0 : volume
        lock.unlock()
    }

    func setVolume(_ vol: Float) {
        let clamped = max(0.0, min(1.0, vol))
        lock.lock()
        volume = clamped
        if !isMuted {
            playerNode?.volume = clamped
        }
        lock.unlock()
    }

    func stop() {
        lock.lock()
        playerNode?.stop()
        engine?.stop()
        engine = nil
        playerNode = nil
        format = nil
        scheduledBuffers = 0
        lock.unlock()
    }

    func enqueuePcm16(_ pcmData: Data, sampleRate: Double, channels: Int) {
        let ch = max(1, min(2, channels))
        let sr = sampleRate >= 8000 ? sampleRate : 48_000
        let frameCount = pcmData.count / (ch * 2)
        guard frameCount > 0 else { return }

        lock.lock()
        if engine == nil || format?.sampleRate != sr || Int(format?.channelCount ?? 0) != ch {
            setupEngineLocked(sampleRate: sr, channels: ch)
        }
        guard let player = playerNode, let audioFmt = format else {
            lock.unlock()
            return
        }
        if scheduledBuffers >= maxQueuedBuffers {
            // Drop excess stale packet to preserve tight A/V sync
            lock.unlock()
            return
        }
        let mutedNow = isMuted
        let gainNow = volume
        scheduledBuffers += 1
        lock.unlock()

        guard let buffer = AVAudioPCMBuffer(pcmFormat: audioFmt, frameCapacity: AVAudioFrameCount(frameCount)) else {
            decrementScheduled()
            return
        }
        buffer.frameLength = AVAudioFrameCount(frameCount)

        guard let channelData = buffer.floatChannelData else {
            decrementScheduled()
            return
        }

        let knee: Float = 0.85
        let headroom: Float = 0.135
        let effectiveGain: Float = mutedNow ? 0.0 : gainNow

        pcmData.withUnsafeBytes { raw in
            let samples = raw.bindMemory(to: Int16.self)
            for frame in 0..<frameCount {
                for c in 0..<ch {
                    let s16 = Int16(littleEndian: samples[frame * ch + c])
                    let norm = (Float(s16) / 32768.0) * effectiveGain
                    let absNorm = abs(norm)
                    let limited: Float
                    if absNorm <= knee {
                        limited = norm
                    } else {
                        let sign: Float = norm >= 0 ? 1.0 : -1.0
                        limited = sign * (knee + headroom * Float(tanh(Double((absNorm - knee) / headroom))))
                    }
                    channelData[c][frame] = limited
                }
            }
        }

        player.scheduleBuffer(buffer) { [weak self] in
            self?.decrementScheduled()
        }
        if !player.isPlaying {
            player.play()
        }
    }

    private func decrementScheduled() {
        lock.lock()
        scheduledBuffers = max(0, scheduledBuffers - 1)
        lock.unlock()
    }

    private func setupEngineLocked(sampleRate: Double, channels: Int) {
        playerNode?.stop()
        engine?.stop()

        let newEngine = AVAudioEngine()
        let newPlayer = AVAudioPlayerNode()
        guard let fmt = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: AVAudioChannelCount(channels),
            interleaved: false
        ) else { return }

        newEngine.attach(newPlayer)
        newEngine.connect(newPlayer, to: newEngine.mainMixerNode, format: fmt)
        newPlayer.volume = isMuted ? 0.0 : volume
        do {
            try newEngine.start()
            newPlayer.play()
            engine = newEngine
            playerNode = newPlayer
            format = fmt
            scheduledBuffers = 0
        } catch {
            engine = nil
            playerNode = nil
            format = nil
        }
    }
}

// MARK: - Fallback Hardware H.264 Decoder (VTDecompressionSession)

private final class MirrorH264HardwareDecoder: @unchecked Sendable {
    private let lock = NSLock()
    private var sps: Data?
    private var pps: Data?
    private var formatDesc: CMVideoFormatDescription?
    private var session: VTDecompressionSession?

    func reset() {
        lock.lock()
        defer { lock.unlock() }
        if let s = session {
            VTDecompressionSessionInvalidate(s)
        }
        session = nil
        formatDesc = nil
        sps = nil
        pps = nil
    }

    func decodeAnnexB(_ data: Data, ptsUs: Int64, onPixelBuffer: @escaping (CVPixelBuffer) -> Void) {
        let nalUnits = splitAnnexBNALUs(data)
        for nalu in nalUnits {
            guard let firstByte = nalu.first else { continue }
            let nalType = firstByte & 0x1F
            switch nalType {
            case 7:
                lock.lock()
                sps = nalu
                rebuildSessionLocked()
                lock.unlock()
            case 8:
                lock.lock()
                pps = nalu
                rebuildSessionLocked()
                lock.unlock()
            case 1, 5:
                decodeVideoNALU(nalu, ptsUs: ptsUs, onPixelBuffer: onPixelBuffer)
            default:
                break
            }
        }
    }

    private func rebuildSessionLocked() {
        guard let sps, let pps else { return }
        var newDesc: CMVideoFormatDescription?
        let status: OSStatus = sps.withUnsafeBytes { spsRaw in
            pps.withUnsafeBytes { ppsRaw in
                guard let spsPtr = spsRaw.bindMemory(to: UInt8.self).baseAddress,
                      let ppsPtr = ppsRaw.bindMemory(to: UInt8.self).baseAddress else { return -1 }
                let pointers: [UnsafePointer<UInt8>] = [spsPtr, ppsPtr]
                let sizes: [Int] = [sps.count, pps.count]
                return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: kCFAllocatorDefault,
                    parameterSetCount: 2,
                    parameterSetPointers: pointers,
                    parameterSetSizes: sizes,
                    nalUnitHeaderLength: 4,
                    formatDescriptionOut: &newDesc
                )
            }
        }
        guard status == noErr, let desc = newDesc else { return }
        formatDesc = desc
        if let old = session {
            VTDecompressionSessionInvalidate(old)
            session = nil
        }
        let attrs: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferMetalCompatibilityKey: true
        ]
        var newSession: VTDecompressionSession?
        VTDecompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            formatDescription: desc,
            decoderSpecification: nil,
            imageBufferAttributes: attrs as CFDictionary,
            outputCallback: nil,
            decompressionSessionOut: &newSession
        )
        session = newSession
    }

    private func decodeVideoNALU(_ nalu: Data, ptsUs: Int64, onPixelBuffer: @escaping (CVPixelBuffer) -> Void) {
        lock.lock()
        let curSession = session
        let curDesc = formatDesc
        lock.unlock()
        guard let curSession, let curDesc else { return }

        var avcc = Data(capacity: 4 + nalu.count)
        var lenBE = UInt32(nalu.count).bigEndian
        withUnsafeBytes(of: &lenBE) { avcc.append(contentsOf: $0) }
        avcc.append(nalu)

        let byteCount = avcc.count
        var blockBuffer: CMBlockBuffer?
        let status = avcc.withUnsafeBytes { raw -> OSStatus in
            guard let base = raw.baseAddress else { return -1 }
            var buf: CMBlockBuffer?
            let s1 = CMBlockBufferCreateWithMemoryBlock(
                allocator: kCFAllocatorDefault,
                memoryBlock: nil,
                blockLength: byteCount,
                blockAllocator: kCFAllocatorDefault,
                customBlockSource: nil,
                offsetToData: 0,
                dataLength: byteCount,
                flags: 0,
                blockBufferOut: &buf
            )
            guard s1 == kCMBlockBufferNoErr, let b = buf else { return s1 }
            let s2 = CMBlockBufferReplaceDataBytes(
                with: base,
                blockBuffer: b,
                offsetIntoDestination: 0,
                dataLength: byteCount
            )
            blockBuffer = b
            return s2
        }
        guard status == kCMBlockBufferNoErr, let blockBuffer else { return }

        var sampleBuffer: CMSampleBuffer?
        var sampleSize = avcc.count
        var timing = CMSampleTimingInfo(
            duration: .invalid,
            presentationTimeStamp: CMTime(value: ptsUs, timescale: 1_000_000),
            decodeTimeStamp: .invalid
        )
        let sbStatus = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: blockBuffer,
            formatDescription: curDesc,
            sampleCount: 1,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &sampleSize,
            sampleBufferOut: &sampleBuffer
        )
        guard sbStatus == noErr, let sampleBuffer else { return }

        let decodeFlags: VTDecodeFrameFlags = [._EnableAsynchronousDecompression]
        VTDecompressionSessionDecodeFrame(
            curSession,
            sampleBuffer: sampleBuffer,
            flags: decodeFlags,
            infoFlagsOut: nil
        ) { status, _, imageBuffer, _, _ in
            if status == noErr, let pb = imageBuffer {
                onPixelBuffer(pb)
            }
        }
    }
}

private func splitAnnexBNALUs(_ data: Data) -> [Data] {
    let bytes = [UInt8](data)
    var starts: [(offset: Int, codeLen: Int)] = []
    var i = 0
    while i + 2 < bytes.count {
        if bytes[i] == 0 && bytes[i + 1] == 0 {
            if bytes[i + 2] == 1 {
                starts.append((i, 3))
                i += 3
                continue
            } else if i + 3 < bytes.count && bytes[i + 2] == 0 && bytes[i + 3] == 1 {
                starts.append((i, 4))
                i += 4
                continue
            }
        }
        i += 1
    }
    guard !starts.isEmpty else { return [data] }
    var result: [Data] = []
    for idx in 0..<starts.count {
        let start = starts[idx].offset + starts[idx].codeLen
        let end = (idx + 1 < starts.count) ? starts[idx + 1].offset : bytes.count
        if end > start {
            result.append(Data(bytes[start..<end]))
        }
    }
    return result
}
