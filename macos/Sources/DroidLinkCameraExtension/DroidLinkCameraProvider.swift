import CoreGraphics
import CoreImage
import CoreMedia
import CoreMediaIO
import CoreVideo
import Foundation
import IOKit.audio
import os.log

private let cameraLog = Logger(subsystem: "com.droidlink.macos.camera-extension", category: "CMIOProvider")

/// CoreMediaIO System Extension Provider exposing "DroidLink Virtual Camera" natively to
/// Zoom, Google Meet, Microsoft Teams, OBS, FaceTime, and Photo Booth.
final class DroidLinkCameraProviderSource: NSObject, CMIOExtensionProviderSource {
    private(set) var provider: CMIOExtensionProvider!
    private var deviceSource: DroidLinkCameraDeviceSource!

    init(clientQueue: DispatchQueue?) {
        super.init()
        self.provider = CMIOExtensionProvider(source: self, clientQueue: clientQueue)
        self.deviceSource = DroidLinkCameraDeviceSource(localizedName: "DroidLink Virtual Camera")
        do {
            try provider.addDevice(deviceSource.device)
            cameraLog.info("Registered DroidLink Virtual Camera CMIOExtensionDevice")
        } catch {
            cameraLog.error("Failed to register CMIOExtensionDevice: \(error.localizedDescription, privacy: .public)")
        }
    }

    func connect(to client: CMIOExtensionClient) throws {
        cameraLog.info("CMIO client connected: \(client.signingID ?? "unknown", privacy: .public)")
    }

    func disconnect(from client: CMIOExtensionClient) {
        cameraLog.info("CMIO client disconnected: \(client.signingID ?? "unknown", privacy: .public)")
    }

    var availableProperties: Set<CMIOExtensionProperty> {
        return [.providerManufacturer]
    }

    func providerProperties(forProperties properties: Set<CMIOExtensionProperty>) throws -> CMIOExtensionProviderProperties {
        let props = CMIOExtensionProviderProperties(dictionary: [:])
        if properties.contains(.providerManufacturer) {
            props.manufacturer = "DroidLink"
        }
        return props
    }

    func setProviderProperties(_ providerProperties: CMIOExtensionProviderProperties) throws {
        // Provider properties are read-only.
    }
}

/// Virtual camera device exposing a Source stream (consumed by video-conferencing apps)
/// and a Sink stream (allowing direct CMIO injection in addition to App Group shared memory IPC).
final class DroidLinkCameraDeviceSource: NSObject, CMIOExtensionDeviceSource {
    private(set) var device: CMIOExtensionDevice!
    private var sourceStreamSource: DroidLinkCameraStreamSource!
    private var sinkStreamSource: DroidLinkCameraSinkStreamSource!

    private let frameQueue = DispatchQueue(label: "com.droidlink.camera.frames", qos: .userInteractive)
    private let ipcBridge = SharedCameraFrameBridge()
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private var timer: DispatchSourceTimer?
    private var activeClientCount = 0
    private var standbyBuffer720: CVPixelBuffer?
    private var standbyBuffer1080: CVPixelBuffer?

    private let deviceUUID = UUID(uuidString: "D401D110-4A10-4C9B-B712-901234567890")!
    private let sourceStreamUUID = UUID(uuidString: "D401D110-4A11-4C9B-B712-901234567891")!
    private let sinkStreamUUID = UUID(uuidString: "D401D110-4A12-4C9B-B712-901234567892")!

    init(localizedName: String) {
        super.init()
        self.device = CMIOExtensionDevice(
            localizedName: localizedName,
            deviceID: deviceUUID,
            legacyDeviceID: "com.droidlink.macos.virtual-camera",
            source: self
        )

        let formats = Self.buildSupportedFormats()
        self.sourceStreamSource = DroidLinkCameraStreamSource(
            localizedName: "DroidLink Camera",
            streamID: sourceStreamUUID,
            formats: formats,
            deviceSource: self
        )
        self.sinkStreamSource = DroidLinkCameraSinkStreamSource(
            localizedName: "DroidLink Camera Sink",
            streamID: sinkStreamUUID,
            formats: formats,
            deviceSource: self
        )

        do {
            try device.addStream(sourceStreamSource.stream)
            try device.addStream(sinkStreamSource.stream)
        } catch {
            cameraLog.error("Failed adding CMIO streams: \(error.localizedDescription, privacy: .public)")
        }

        self.standbyBuffer720 = Self.renderStandbySlate(width: 1280, height: 720)
        self.standbyBuffer1080 = Self.renderStandbySlate(width: 1920, height: 1080)
    }

    var availableProperties: Set<CMIOExtensionProperty> {
        return [.deviceTransportType, .deviceModel]
    }

    func deviceProperties(forProperties properties: Set<CMIOExtensionProperty>) throws -> CMIOExtensionDeviceProperties {
        let props = CMIOExtensionDeviceProperties(dictionary: [:])
        if properties.contains(.deviceTransportType) {
            props.transportType = kIOAudioDeviceTransportTypeVirtual
        }
        if properties.contains(.deviceModel) {
            props.model = "DroidLink Android Virtual Webcam v2"
        }
        return props
    }

    func setDeviceProperties(_ deviceProperties: CMIOExtensionDeviceProperties) throws {
        // No mutable device properties required.
    }

    func startStreaming() {
        frameQueue.async { [weak self] in
            guard let self else { return }
            self.activeClientCount += 1
            guard self.timer == nil else { return }

            let timer = DispatchSource.makeTimerSource(flags: .strict, queue: self.frameQueue)
            timer.schedule(deadline: .now(), repeating: .milliseconds(33), leeway: .milliseconds(2))
            timer.setEventHandler { [weak self] in
                self?.emitNextVideoFrame()
            }
            timer.resume()
            self.timer = timer
            cameraLog.info("Started DroidLink Virtual Camera frame pump (30 FPS)")
        }
    }

    func stopStreaming() {
        frameQueue.async { [weak self] in
            guard let self else { return }
            self.activeClientCount = max(0, self.activeClientCount - 1)
            if self.activeClientCount == 0 {
                self.timer?.cancel()
                self.timer = nil
                cameraLog.info("Stopped DroidLink Virtual Camera frame pump")
            }
        }
    }

    func forwardSinkSampleBuffer(_ sampleBuffer: CMSampleBuffer) {
        let nowHostTime = CMClockGetTime(CMClockGetHostTimeClock())
        sourceStreamSource.stream.send(
            sampleBuffer,
            discontinuity: [],
            hostTimeInNanoseconds: UInt64(CMTimeGetSeconds(nowHostTime) * 1_000_000_000.0)
        )
    }

    private func emitNextVideoFrame() {
        let targetFormat = sourceStreamSource.activeFormat
        let dims = CMVideoFormatDescriptionGetDimensions(targetFormat.formatDescription)
        let targetW = Int(dims.width)
        let targetH = Int(dims.height)

        let pixelBuffer: CVPixelBuffer?
        if let frame = ipcBridge.readLatestFrame() {
            pixelBuffer = buildPixelBuffer(
                from: frame.bgraData,
                srcWidth: Int(frame.header.width),
                srcHeight: Int(frame.header.height),
                srcBytesPerRow: Int(frame.header.bytesPerRow),
                orientationDegrees: Int(frame.header.orientationDegrees),
                targetWidth: targetW,
                targetHeight: targetH
            )
        } else {
            pixelBuffer = (targetW >= 1920) ? standbyBuffer1080 : standbyBuffer720
        }

        guard let buffer = pixelBuffer else { return }
        emit(pixelBuffer: buffer)
    }

    private func emit(pixelBuffer: CVPixelBuffer) {
        var formatDesc: CMVideoFormatDescription?
        let fmtStatus = CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pixelBuffer,
            formatDescriptionOut: &formatDesc
        )
        guard fmtStatus == noErr, let formatDesc else { return }

        let now = CMClockGetTime(CMClockGetHostTimeClock())
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: 30),
            presentationTimeStamp: now,
            decodeTimeStamp: .invalid
        )
        var sampleBuffer: CMSampleBuffer?
        let sbStatus = CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pixelBuffer,
            formatDescription: formatDesc,
            sampleTiming: &timing,
            sampleBufferOut: &sampleBuffer
        )
        guard sbStatus == noErr, let sampleBuffer else { return }

        let hostTimeNs = UInt64(CMTimeGetSeconds(now) * 1_000_000_000.0)
        sourceStreamSource.stream.send(
            sampleBuffer,
            discontinuity: [],
            hostTimeInNanoseconds: hostTimeNs
        )
    }

    private func buildPixelBuffer(
        from data: Data,
        srcWidth: Int,
        srcHeight: Int,
        srcBytesPerRow: Int,
        orientationDegrees: Int,
        targetWidth: Int,
        targetHeight: Int
    ) -> CVPixelBuffer? {
        var srcBuffer: CVPixelBuffer?
        let attrs: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:]
        ]
        guard CVPixelBufferCreate(
            kCFAllocatorDefault,
            srcWidth,
            srcHeight,
            kCVPixelFormatType_32BGRA,
            attrs as CFDictionary,
            &srcBuffer
        ) == kCVReturnSuccess, let srcBuffer else {
            return nil
        }

        CVPixelBufferLockBaseAddress(srcBuffer, [])
        if let dstBase = CVPixelBufferGetBaseAddress(srcBuffer) {
            let dstRowBytes = CVPixelBufferGetBytesPerRow(srcBuffer)
            data.withUnsafeBytes { raw in
                guard let ptr = raw.baseAddress else { return }
                let copyRowBytes = min(srcBytesPerRow, dstRowBytes)
                for row in 0..<srcHeight {
                    memcpy(
                        dstBase.advanced(by: row * dstRowBytes),
                        ptr.advanced(by: row * srcBytesPerRow),
                        copyRowBytes
                    )
                }
            }
        }
        CVPixelBufferUnlockBaseAddress(srcBuffer, [])

        // Fast path when dimensions and orientation already match
        if srcWidth == targetWidth && srcHeight == targetHeight && orientationDegrees == 0 {
            return srcBuffer
        }

        // Apply rotation + aspect-fit scaling into target format dimensions
        var ciImage = CIImage(cvPixelBuffer: srcBuffer)
        let cgOrientation: CGImagePropertyOrientation = switch orientationDegrees {
        case 90: .right
        case 180: .down
        case 270: .left
        default: .up
        }
        if cgOrientation != .up {
            ciImage = ciImage.oriented(cgOrientation)
        }

        let extent = ciImage.extent
        guard extent.width > 0, extent.height > 0 else { return srcBuffer }
        let scale = min(CGFloat(targetWidth) / extent.width, CGFloat(targetHeight) / extent.height)
        let scaled = ciImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let tx = (CGFloat(targetWidth) - scaled.extent.width) / 2.0 - scaled.extent.origin.x
        let ty = (CGFloat(targetHeight) - scaled.extent.height) / 2.0 - scaled.extent.origin.y
        let positioned = scaled.transformed(by: CGAffineTransform(translationX: tx, y: ty))

        var outBuffer: CVPixelBuffer?
        guard CVPixelBufferCreate(
            kCFAllocatorDefault,
            targetWidth,
            targetHeight,
            kCVPixelFormatType_32BGRA,
            attrs as CFDictionary,
            &outBuffer
        ) == kCVReturnSuccess, let outBuffer else {
            return srcBuffer
        }

        ciContext.render(
            positioned,
            to: outBuffer,
            bounds: CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight),
            colorSpace: CGColorSpaceCreateDeviceRGB()
        )
        return outBuffer
    }

    private static func buildSupportedFormats() -> [CMIOExtensionStreamFormat] {
        let presets: [(Int32, Int32)] = [(1280, 720), (1920, 1080)]
        var formats: [CMIOExtensionStreamFormat] = []
        for (w, h) in presets {
            var desc: CMVideoFormatDescription?
            let status = CMVideoFormatDescriptionCreate(
                allocator: kCFAllocatorDefault,
                codecType: kCVPixelFormatType_32BGRA,
                width: w,
                height: h,
                extensions: nil,
                formatDescriptionOut: &desc
            )
            if status == noErr, let desc {
                formats.append(
                    CMIOExtensionStreamFormat(
                        formatDescription: desc,
                        maxFrameDuration: CMTime(value: 1, timescale: 30),
                        minFrameDuration: CMTime(value: 1, timescale: 60),
                        validFrameDurations: nil
                    )
                )
            }
        }
        return formats
    }

    private static func renderStandbySlate(width: Int, height: Int) -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        let attrs: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:]
        ]
        guard CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            attrs as CFDictionary,
            &buffer
        ) == kCVReturnSuccess, let buffer else {
            return nil
        }

        CVPixelBufferLockBaseAddress(buffer, [])
        if let base = CVPixelBufferGetBaseAddress(buffer),
           let ctx = CGContext(
               data: base,
               width: width,
               height: height,
               bitsPerComponent: 8,
               bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
               space: CGColorSpaceCreateDeviceRGB(),
               bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
           ) {
            ctx.setFillColor(CGColor(red: 0.08, green: 0.09, blue: 0.13, alpha: 1.0))
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

            // Draw subtle glowing camera ring in the center so apps immediately show a clean standby signal.
            let center = CGPoint(x: CGFloat(width) / 2.0, y: CGFloat(height) / 2.0)
            let radius = CGFloat(min(width, height)) * 0.14
            ctx.setStrokeColor(CGColor(red: 0.25, green: 0.62, blue: 1.0, alpha: 0.85))
            ctx.setLineWidth(6.0)
            ctx.addArc(center: center, radius: radius, startAngle: 0, endAngle: .pi * 2, clockwise: false)
            ctx.strokePath()

            ctx.setFillColor(CGColor(red: 0.25, green: 0.62, blue: 1.0, alpha: 0.22))
            ctx.addArc(center: center, radius: radius * 0.65, startAngle: 0, endAngle: .pi * 2, clockwise: false)
            ctx.fillPath()
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        return buffer
    }
}

/// CMIO Source stream consumed by macOS apps (Zoom, Google Meet, Microsoft Teams, Photo Booth).
final class DroidLinkCameraStreamSource: NSObject, CMIOExtensionStreamSource {
    private(set) var stream: CMIOExtensionStream!
    let formats: [CMIOExtensionStreamFormat]
    private(set) var activeFormatIndex: Int = 0
    private weak var deviceSource: DroidLinkCameraDeviceSource?

    var activeFormat: CMIOExtensionStreamFormat {
        formats[min(activeFormatIndex, max(0, formats.count - 1))]
    }

    init(
        localizedName: String,
        streamID: UUID,
        formats: [CMIOExtensionStreamFormat],
        deviceSource: DroidLinkCameraDeviceSource
    ) {
        self.formats = formats
        self.deviceSource = deviceSource
        super.init()
        self.stream = CMIOExtensionStream(
            localizedName: localizedName,
            streamID: streamID,
            direction: .source,
            clockType: .hostTime,
            source: self
        )
    }

    var availableProperties: Set<CMIOExtensionProperty> {
        return [.streamActiveFormatIndex, .streamFrameDuration]
    }

    func streamProperties(forProperties properties: Set<CMIOExtensionProperty>) throws -> CMIOExtensionStreamProperties {
        let props = CMIOExtensionStreamProperties(dictionary: [:])
        if properties.contains(.streamActiveFormatIndex) {
            props.activeFormatIndex = activeFormatIndex
        }
        if properties.contains(.streamFrameDuration) {
            props.frameDuration = CMTime(value: 1, timescale: 30)
        }
        return props
    }

    func setStreamProperties(_ streamProperties: CMIOExtensionStreamProperties) throws {
        if let idx = streamProperties.activeFormatIndex, idx >= 0, idx < formats.count {
            activeFormatIndex = idx
        }
    }

    func authorizedToStartStream(for client: CMIOExtensionClient) -> Bool {
        return true
    }

    func startStream() throws {
        deviceSource?.startStreaming()
    }

    func stopStream() throws {
        deviceSource?.stopStreaming()
    }
}

/// Optional CMIO Sink stream allowing the host app to push CMSampleBuffers directly via CMIO API.
final class DroidLinkCameraSinkStreamSource: NSObject, CMIOExtensionStreamSource {
    private(set) var stream: CMIOExtensionStream!
    let formats: [CMIOExtensionStreamFormat]
    private weak var deviceSource: DroidLinkCameraDeviceSource?
    private var activeClient: CMIOExtensionClient?

    init(
        localizedName: String,
        streamID: UUID,
        formats: [CMIOExtensionStreamFormat],
        deviceSource: DroidLinkCameraDeviceSource
    ) {
        self.formats = formats
        self.deviceSource = deviceSource
        super.init()
        self.stream = CMIOExtensionStream(
            localizedName: localizedName,
            streamID: streamID,
            direction: .sink,
            clockType: .hostTime,
            source: self
        )
    }

    var availableProperties: Set<CMIOExtensionProperty> {
        return [.streamActiveFormatIndex, .streamSinkBufferQueueSize, .streamSinkBuffersRequiredForStartup]
    }

    func streamProperties(forProperties properties: Set<CMIOExtensionProperty>) throws -> CMIOExtensionStreamProperties {
        let props = CMIOExtensionStreamProperties(dictionary: [:])
        if properties.contains(.streamActiveFormatIndex) { props.activeFormatIndex = 0 }
        if properties.contains(.streamSinkBufferQueueSize) { props.sinkBufferQueueSize = 2 }
        if properties.contains(.streamSinkBuffersRequiredForStartup) { props.sinkBuffersRequiredForStartup = 1 }
        return props
    }

    func setStreamProperties(_ streamProperties: CMIOExtensionStreamProperties) throws {}

    func authorizedToStartStream(for client: CMIOExtensionClient) -> Bool {
        activeClient = client
        return true
    }

    func startStream() throws {
        consumeNextBuffer()
    }

    func stopStream() throws {
        activeClient = nil
    }

    private func consumeNextBuffer() {
        guard let client = activeClient else { return }
        stream.consumeSampleBuffer(from: client) { [weak self] sampleBuffer, _, _, _, error in
            guard let self, error == nil else { return }
            if let sampleBuffer {
                self.deviceSource?.forwardSinkSampleBuffer(sampleBuffer)
            }
            self.consumeNextBuffer()
        }
    }
}
