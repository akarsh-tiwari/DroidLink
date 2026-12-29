// Built with DroidLink by Vaibhav Tripathi.

import AVFoundation
import Combine
import CoreMedia
import CoreVideo
import DroidLinkCore
import Foundation
import Network
import VideoToolbox

public enum CameraStreamResolution: String, CaseIterable, Identifiable, Sendable {
    case hd720p = "720p"
    case fhd1080p = "1080p"

    public var id: String { rawValue }
    public var width: Int32 { self == .fhd1080p ? 1920 : 1280 }
    public var height: Int32 { self == .fhd1080p ? 1080 : 720 }
    public var bitrateBps: Int32 { self == .fhd1080p ? 6_000_000 : 3_200_000 }
    public var preset: AVCaptureSession.Preset { self == .fhd1080p ? .hd1920x1080 : .hd1280x720 }
}

/// Pure VideoToolbox AVCC -> Annex-B H.264 converter used by `IOSCameraStreamService` and verified by unit tests.
public enum H264AnnexBConverter {
    public static let startCode = Data([0x00, 0x00, 0x00, 0x01])

    /// Converts length-prefixed AVCC NALU buffer (4-byte big-endian lengths) into Annex-B stream,
    /// optionally prepending SPS and PPS parameter sets on IDR keyframes.
    public static func convertAVCCToAnnexB(
        avccData: Data,
        parameterSets: [Data] = []
    ) -> Data {
        var output = Data(capacity: avccData.count + parameterSets.count * 32)
        for ps in parameterSets where !ps.isEmpty {
            output.append(startCode)
            output.append(ps)
        }
        var offset = avccData.startIndex
        let end = avccData.endIndex
        while offset + 4 <= end {
            let naluLen = Int(avccData.subdata(in: offset..<(offset + 4)).withUnsafeBytes {
                UInt32(bigEndian: $0.loadUnaligned(as: UInt32.self))
            })
            offset += 4
            guard naluLen > 0, offset + naluLen <= end else { break }
            output.append(startCode)
            output.append(avccData.subdata(in: offset..<(offset + naluLen)))
            offset += naluLen
        }
        return output
    }
}

/// Native iPhone Camera & Mic streaming service to DroidLink Mac Virtual Webcam (port 47924).
/// Uses `AVCaptureSession` + hardware `VTCompressionSession` (H.264 Annex-B) + `AVAudioEngine` (48 kHz mono Int16 PCM).
@MainActor
public final class IOSCameraStreamService: NSObject, ObservableObject, DroidLinkFeatureModule {
    @Published public private(set) var isStreaming: Bool = false
    @Published public private(set) var cameraPermissionGranted: Bool = false
    @Published public private(set) var cameraPosition: AVCaptureDevice.Position = .back
    @Published public private(set) var activeLens: IOSWebcamLens = .wide
    @Published public private(set) var zoomRatio: Double = 1.0
    @Published public var resolution: CameraStreamResolution = .hd720p
    @Published public var torchEnabled: Bool = false
    @Published public var portraitBlurEnabled: Bool = false
    @Published public var micMuted: Bool = false
    @Published public private(set) var liveFps: Double = 0
    @Published public private(set) var statusText: String = "Ready"

    public nonisolated(unsafe) let captureSession = AVCaptureSession()
    public let handledTypes: Set<MessageType> = [
        .avStreamConfig,
        .avStreamStop
    ]

    private weak var router: DroidLinkTransportRouter?
    private let captureQueue = DispatchQueue(label: "com.droidlink.ios.camera.capture", qos: .userInteractive)
    private let networkQueue = DispatchQueue(label: "com.droidlink.ios.camera.net", qos: .userInteractive)
    private nonisolated(unsafe) var videoOutput: AVCaptureVideoDataOutput?
    private nonisolated(unsafe) var activeCaptureDevice: AVCaptureDevice?
    private var compressionSession: VTCompressionSession?
    private var tcpConnection: NWConnection?
    private var audioEngine: AVAudioEngine?
    private var targetHost: String?
    private var targetPort: UInt16 = DroidLinkPorts.virtualWebcamPort
    private var activeSessionId: String?
    private var frameCounter: Int = 0
    private var fpsWindowStart: Date = Date()

    public func attach(router: DroidLinkTransportRouter) {
        self.router = router
    }

    public func configureTarget(host: String, port: UInt16 = DroidLinkPorts.virtualWebcamPort) {
        self.targetHost = host
        self.targetPort = port
    }

    public func requestPermissionsAndPreparePreview() async {
        let videoStatus = AVCaptureDevice.authorizationStatus(for: .video)
        if videoStatus == .notDetermined {
            cameraPermissionGranted = await AVCaptureDevice.requestAccess(for: .video)
        } else {
            cameraPermissionGranted = (videoStatus == .authorized)
        }
        if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            _ = await AVCaptureDevice.requestAccess(for: .audio)
        }
        guard cameraPermissionGranted else {
            statusText = "Camera permission denied"
            return
        }
        configureCaptureSession()
    }

    public func startStreaming() {
        guard !isStreaming else { return }
        guard let host = targetHost, !host.isEmpty else {
            statusText = "Connect to a Mac first"
            return
        }
        guard cameraPermissionGranted else {
            statusText = "Camera permission required"
            return
        }
        guard let nwPort = NWEndpoint.Port(rawValue: targetPort) else { return }

        let sessionId = UUID().uuidString
        activeSessionId = sessionId
        isStreaming = true
        statusText = "Streaming \(resolution.rawValue) H.264..."
        fpsWindowStart = Date()
        frameCounter = 0

        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: NWParameters(tls: nil, tcp: tcp))
        conn.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch state {
                case .ready:
                    self.statusText = "Live to Mac (\(self.resolution.rawValue))"
                case .failed(let error):
                    self.statusText = "Stream error: \(error.localizedDescription)"
                    self.stopStreaming(reason: "tcp_failed")
                default:
                    break
                }
            }
        }
        conn.start(queue: networkQueue)
        self.tcpConnection = conn

        setupVideoToolboxEncoder()
        startAudioCaptureIfUnmuted()

        let startPayload = AvStreamStartPayload(
            sessionId: sessionId,
            video: true,
            audio: !micMuted,
            cameraFacing: cameraPosition == .front ? "front" : "back",
            width: Int(resolution.width),
            height: Int(resolution.height),
            fps: 30,
            bitrateKbps: Int(resolution.bitrateBps / 1000),
            pixelFormat: "h264",
            orientationDegrees: 0,
            framingVersion: 2
        )
        Task {
            try? await router?.send(type: .avStreamStart, payload: startPayload, toDeviceId: nil)
        }
    }

    public func stopStreaming(reason: String = "user_stopped") {
        let prevSessionId = activeSessionId
        activeSessionId = nil
        isStreaming = false
        liveFps = 0
        statusText = "Ready"

        stopAudioCapture()
        teardownVideoToolboxEncoder()
        tcpConnection?.cancel()
        tcpConnection = nil

        if let prevSessionId {
            Task {
                try? await router?.send(
                    type: .avStreamStop,
                    payload: AvStreamStopPayload(sessionId: prevSessionId, reason: reason),
                    toDeviceId: nil
                )
            }
        }
    }

    public func flipCamera() {
        let nextLens: IOSWebcamLens = (activeLens == .front) ? .wide : .front
        _ = applyLiveWebcamControl(
            sessionId: activeSessionId ?? "",
            lens: nextLens,
            zoomRatio: 1.0,
            torchEnabled: nextLens.isRear ? torchEnabled : false,
            portraitBlurEnabled: portraitBlurEnabled
        )
    }

    public func setTorch(_ enabled: Bool) {
        let currentLens = activeLens
        let resolved = IOSWebcamControlClamper.resolveTorch(
            requested: enabled,
            lens: currentLens,
            hasTorchHardware: activeCaptureDevice?.hasTorch ?? currentLens.isRear
        )
        torchEnabled = resolved
        captureQueue.async { [weak self] in
            guard let self,
                  let device = self.activeCaptureDevice ?? self.resolveDevice(for: currentLens),
                  device.hasTorch else { return }
            try? device.lockForConfiguration()
            device.torchMode = resolved ? .on : .off
            device.unlockForConfiguration()
        }
    }

    public func supportedLenses() -> [IOSWebcamLens] {
        var lenses: [IOSWebcamLens] = []
        if AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) != nil {
            lenses.append(.wide)
        }
        if AVCaptureDevice.default(.builtInUltraWideCamera, for: .video, position: .back) != nil {
            lenses.append(.ultrawide)
        }
        if AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front) != nil {
            lenses.append(.front)
        }
        return lenses.isEmpty ? [.wide, .front] : lenses
    }

    public func currentLiveControlSnapshot() -> IOSWebcamControlSnapshot {
        let lenses = supportedLenses()
        let deviceMax = activeCaptureDevice.map { Double($0.activeFormat.videoMaxZoomFactor) } ?? IOSWebcamControlClamper.maxSupportedZoom
        return IOSWebcamControlSnapshot(
            sessionId: activeSessionId ?? "",
            lens: activeLens,
            zoomRatio: zoomRatio,
            minZoomRatio: lenses.contains(.ultrawide) ? 0.5 : 1.0,
            maxZoomRatio: min(IOSWebcamControlClamper.maxSupportedZoom, max(1.0, deviceMax)),
            torchEnabled: torchEnabled,
            portraitBlurEnabled: portraitBlurEnabled,
            supportedLenses: lenses
        )
    }

    /// `[FEAT-20]` Applies lens, zoom, rear-only torch, and portrait blur updates in-place without
    /// tearing down the active H.264 TCP stream or `VTCompressionSession`.
    @discardableResult
    public func applyLiveWebcamControl(
        sessionId: String,
        lens: IOSWebcamLens,
        zoomRatio requestedZoom: Double,
        torchEnabled requestedTorch: Bool,
        portraitBlurEnabled requestedBlur: Bool
    ) -> IOSWebcamControlSnapshot {
        let lenses = supportedLenses()
        let resolvedLens = IOSWebcamControlClamper.resolveLens(lens, supported: lenses)
        let lensChanged = resolvedLens != activeLens
        let device = resolveDevice(for: resolvedLens)
        let deviceMin = device.map { Double($0.minAvailableVideoZoomFactor) } ?? 1.0
        let deviceMax = device.map { Double($0.activeFormat.videoMaxZoomFactor) } ?? IOSWebcamControlClamper.maxSupportedZoom
        let clampedZoom = IOSWebcamControlClamper.clampZoom(
            requestedZoom,
            deviceMin: deviceMin,
            deviceMax: deviceMax
        )
        let resolvedTorch = IOSWebcamControlClamper.resolveTorch(
            requested: requestedTorch,
            lens: resolvedLens,
            hasTorchHardware: device?.hasTorch ?? false
        )

        activeLens = resolvedLens
        cameraPosition = resolvedLens.position
        zoomRatio = clampedZoom
        torchEnabled = resolvedTorch
        portraitBlurEnabled = requestedBlur

        if lensChanged {
            configureCaptureSession(lens: resolvedLens, zoomRatio: clampedZoom, torchEnabled: resolvedTorch)
        } else {
            captureQueue.async { [weak self] in
                guard let self,
                      let targetDevice = self.activeCaptureDevice ?? self.resolveDevice(for: resolvedLens) else { return }
                self.applyHardwareParameters(
                    to: targetDevice,
                    zoomRatio: clampedZoom,
                    torchEnabled: resolvedTorch
                )
            }
        }

        return IOSWebcamControlSnapshot(
            sessionId: sessionId.isEmpty ? (activeSessionId ?? "") : sessionId,
            lens: resolvedLens,
            zoomRatio: clampedZoom,
            minZoomRatio: lenses.contains(.ultrawide) ? 0.5 : 1.0,
            maxZoomRatio: min(IOSWebcamControlClamper.maxSupportedZoom, max(1.0, deviceMax)),
            torchEnabled: resolvedTorch,
            portraitBlurEnabled: requestedBlur,
            supportedLenses: lenses
        )
    }

    public func toggleMicMute() {
        micMuted.toggle()
        if isStreaming {
            if micMuted {
                stopAudioCapture()
            } else {
                startAudioCaptureIfUnmuted()
            }
        }
    }

    public func updateResolution(_ newResolution: CameraStreamResolution) {
        resolution = newResolution
        configureCaptureSession()
        if isStreaming {
            teardownVideoToolboxEncoder()
            setupVideoToolboxEncoder()
        }
    }

    public func handle(envelope: RawWireEnvelope) async {
        switch envelope.type {
        case .avStreamConfig:
            guard let cfg = try? envelope.decodePayload(AvStreamConfigPayload.self) else { return }
            if let facing = cfg.cameraFacing {
                let desired: AVCaptureDevice.Position = (facing == "front") ? .front : .back
                if desired != cameraPosition { flipCamera() }
            }
            if let torch = cfg.torchEnabled { setTorch(torch) }
            if let muted = cfg.micMuted, muted != micMuted { toggleMicMute() }
            if let preset = cfg.resolutionPreset {
                updateResolution(preset.contains("1080") ? .fhd1080p : .hd720p)
            }
        case .avStreamStop:
            stopStreaming(reason: "stopped_by_mac")
        default:
            break
        }
    }

    // MARK: - AVFoundation Capture

    private func configureCaptureSession(
        lens: IOSWebcamLens? = nil,
        zoomRatio targetZoom: Double? = nil,
        torchEnabled targetTorch: Bool? = nil
    ) {
        let resolvedLens = lens ?? activeLens
        let zoomToApply = targetZoom ?? zoomRatio
        let torchToApply = targetTorch ?? torchEnabled
        let preset = resolution.preset
        captureQueue.async { [weak self] in
            guard let self else { return }
            self.captureSession.beginConfiguration()
            self.captureSession.sessionPreset = self.captureSession.canSetSessionPreset(preset) ? preset : .hd1280x720
            for input in self.captureSession.inputs {
                self.captureSession.removeInput(input)
            }
            if let device = self.resolveDevice(for: resolvedLens),
               let input = try? AVCaptureDeviceInput(device: device),
               self.captureSession.canAddInput(input) {
                self.captureSession.addInput(input)
                self.activeCaptureDevice = device
                self.applyHardwareParameters(
                    to: device,
                    zoomRatio: zoomToApply,
                    torchEnabled: resolvedLens.isRear && torchToApply
                )
            }
            if self.videoOutput == nil {
                let output = AVCaptureVideoDataOutput()
                output.alwaysDiscardsLateVideoFrames = true
                output.videoSettings = [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
                ]
                output.setSampleBufferDelegate(self, queue: self.captureQueue)
                if self.captureSession.canAddOutput(output) {
                    self.captureSession.addOutput(output)
                    self.videoOutput = output
                }
            }
            self.captureSession.commitConfiguration()
            if !self.captureSession.isRunning {
                self.captureSession.startRunning()
            }
        }
    }

    private nonisolated func resolveDevice(for lens: IOSWebcamLens) -> AVCaptureDevice? {
        if let exact = AVCaptureDevice.default(lens.deviceType, for: .video, position: lens.position) {
            return exact
        }
        return AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: lens.position)
            ?? AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
    }

    private nonisolated func applyHardwareParameters(
        to device: AVCaptureDevice,
        zoomRatio: Double,
        torchEnabled: Bool
    ) {
        try? device.lockForConfiguration()
        let clamped = IOSWebcamControlClamper.clampZoom(
            zoomRatio,
            deviceMin: Double(device.minAvailableVideoZoomFactor),
            deviceMax: Double(device.activeFormat.videoMaxZoomFactor)
        )
        device.videoZoomFactor = CGFloat(clamped)
        if device.hasTorch {
            device.torchMode = torchEnabled ? .on : .off
        }
        device.unlockForConfiguration()
    }

    // MARK: - VideoToolbox Hardware H.264 Encoder

    private func setupVideoToolboxEncoder() {
        teardownVideoToolboxEncoder()
        var session: VTCompressionSession?
        let status = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            width: resolution.width,
            height: resolution.height,
            codecType: kCMVideoCodecType_H264,
            encoderSpecification: nil,
            imageBufferAttributes: nil,
            compressedDataAllocator: nil,
            outputCallback: { outputCallbackRefCon, _, status, _, sampleBuffer in
                guard status == noErr,
                      let refCon = outputCallbackRefCon,
                      let sampleBuffer else { return }
                let service = Unmanaged<IOSCameraStreamService>.fromOpaque(refCon).takeUnretainedValue()
                service.handleEncodedVideoSample(sampleBuffer)
            },
            refcon: Unmanaged.passUnretained(self).toOpaque(),
            compressionSessionOut: &session
        )
        guard status == noErr, let session else { return }
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_H264_Baseline_AutoLevel)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: 30 as CFNumber)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate, value: resolution.bitrateBps as CFNumber)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: 30 as CFNumber)
        VTCompressionSessionPrepareToEncodeFrames(session)
        self.compressionSession = session
    }

    private func teardownVideoToolboxEncoder() {
        if let session = compressionSession {
            VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
            VTCompressionSessionInvalidate(session)
        }
        compressionSession = nil
    }

    private nonisolated func handleEncodedVideoSample(_ sampleBuffer: CMSampleBuffer) {
        guard let dataBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { return }
        var isKeyframe = false
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[CFString: Any]],
           let first = attachments.first {
            let notSync = (first[kCMSampleAttachmentKey_NotSync] as? Bool) ?? false
            isKeyframe = !notSync
        }

        var paramSets: [Data] = []
        if isKeyframe, let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer) {
            var spsPtr: UnsafePointer<UInt8>?
            var spsSize = 0
            var ppsPtr: UnsafePointer<UInt8>?
            var ppsSize = 0
            if CMVideoFormatDescriptionGetH264ParameterSetAtIndex(formatDesc, parameterSetIndex: 0, parameterSetPointerOut: &spsPtr, parameterSetSizeOut: &spsSize, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil) == noErr,
               let spsPtr {
                paramSets.append(Data(bytes: spsPtr, count: spsSize))
            }
            if CMVideoFormatDescriptionGetH264ParameterSetAtIndex(formatDesc, parameterSetIndex: 1, parameterSetPointerOut: &ppsPtr, parameterSetSizeOut: &ppsSize, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil) == noErr,
               let ppsPtr {
                paramSets.append(Data(bytes: ppsPtr, count: ppsSize))
            }
        }

        var totalLength = 0
        var rawPtr: UnsafeMutablePointer<Int8>?
        guard CMBlockBufferGetDataPointer(dataBuffer, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &totalLength, dataPointerOut: &rawPtr) == kCMBlockBufferNoErr,
              let rawPtr, totalLength > 0 else { return }
        let avccData = Data(bytes: rawPtr, count: totalLength)
        let annexB = H264AnnexBConverter.convertAVCCToAnnexB(avccData: avccData, parameterSets: paramSets)
        guard !annexB.isEmpty else { return }

        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let ptsUs = pts.isValid ? Int64(CMTimeGetSeconds(pts) * 1_000_000) : Int64(Date().timeIntervalSince1970 * 1_000_000)
        let packet = AvStreamV2Packet(
            kind: .videoH264AnnexB,
            flags: isKeyframe ? AvStreamV2Packet.flagKeyframe : 0,
            orientationDegrees: 0,
            ptsUs: ptsUs,
            payload: annexB
        )
        let encodedBytes = packet.encode()
        Task { @MainActor [weak self] in
            guard let self, self.isStreaming else { return }
            self.tcpConnection?.send(content: encodedBytes, completion: .contentProcessed { _ in })
            self.recordEncodedFrameTelemetry()
        }
    }

    private func recordEncodedFrameTelemetry() {
        frameCounter += 1
        let elapsed = Date().timeIntervalSince(fpsWindowStart)
        if elapsed >= 1.5 {
            let measured = Double(frameCounter) / elapsed
            liveFps = measured
            frameCounter = 0
            fpsWindowStart = Date()
            if let sessionId = activeSessionId {
                let telemetry = AvStreamTelemetryPayload(
                    sessionId: sessionId,
                    width: Int(resolution.width),
                    height: Int(resolution.height),
                    fps: measured,
                    bitrateKbps: Int(resolution.bitrateBps / 1000),
                    orientationDegrees: 0,
                    cameraFacing: cameraPosition == .front ? "front" : "back",
                    codecName: "h264-videotoolbox"
                )
                Task {
                    try? await router?.send(type: .avStreamTelemetry, payload: telemetry, toDeviceId: nil)
                }
            }
        }
    }

    // MARK: - 48 kHz Mono Int16 PCM Mic Capture

    private func startAudioCaptureIfUnmuted() {
        guard !micMuted else { return }
        stopAudioCapture()
        let audioSession = AVAudioSession.sharedInstance()
        try? audioSession.setCategory(.playAndRecord, mode: .videoChat, options: [.defaultToSpeaker, .allowBluetooth])
        try? audioSession.setPreferredSampleRate(48_000)
        try? audioSession.setActive(true)

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let hwFormat = inputNode.outputFormat(forBus: 0)
        guard let targetFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48_000, channels: 1, interleaved: true),
              let converter = AVAudioConverter(from: hwFormat, to: targetFormat) else { return }

        inputNode.installTap(onBus: 0, bufferSize: 1024, format: hwFormat) { [weak self] buffer, _ in
            guard let self else { return }
            let frameCap = AVAudioFrameCount(Double(buffer.frameLength) * (48_000.0 / max(1, hwFormat.sampleRate))) + 32
            guard let outBuf = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: frameCap) else { return }
            var err: NSError?
            var consumed = false
            converter.convert(to: outBuf, error: &err) { _, outStatus in
                if consumed {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                consumed = true
                outStatus.pointee = .haveData
                return buffer
            }
            guard err == nil, outBuf.frameLength > 0, let channelData = outBuf.int16ChannelData else { return }
            let byteCount = Int(outBuf.frameLength) * MemoryLayout<Int16>.size
            let pcmData = Data(bytes: channelData[0], count: byteCount)
            let packet = AvStreamV2Packet(
                kind: .audioPcm48kMono,
                flags: 0,
                orientationDegrees: 0,
                ptsUs: Int64(Date().timeIntervalSince1970 * 1_000_000),
                payload: pcmData
            ).encode()
            Task { @MainActor [weak self] in
                guard let self, self.isStreaming, !self.micMuted else { return }
                self.tcpConnection?.send(content: packet, completion: .contentProcessed { _ in })
            }
        }
        try? engine.start()
        self.audioEngine = engine
    }

    private func stopAudioCapture() {
        audioEngine?.inputNode.removeTap(onBus: 0)
        audioEngine?.stop()
        audioEngine = nil
    }
}

extension IOSCameraStreamService: AVCaptureVideoDataOutputSampleBufferDelegate {
    nonisolated public func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let duration = CMSampleBufferGetDuration(sampleBuffer)
        Task { @MainActor [weak self] in
            guard let self, self.isStreaming, let session = self.compressionSession else { return }
            var flags: VTEncodeInfoFlags = []
            VTCompressionSessionEncodeFrame(
                session,
                imageBuffer: pixelBuffer,
                presentationTimeStamp: pts,
                duration: duration,
                frameProperties: nil,
                sourceFrameRefcon: nil,
                infoFlagsOut: &flags
            )
        }
    }
}
