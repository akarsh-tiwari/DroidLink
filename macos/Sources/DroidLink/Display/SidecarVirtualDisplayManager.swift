// Built with DroidLink by Vaibhav Tripathi.

import DroidLinkCore
import Foundation

#if os(macOS)
#if canImport(AppKit)
import AppKit
#endif
#if canImport(CoreGraphics)
import CoreGraphics
#endif
#if canImport(CoreMedia)
import CoreMedia
#endif
#if canImport(CoreVideo)
import CoreVideo
#endif
#if canImport(Darwin)
import Darwin
#endif
#if canImport(Network)
import Network
#endif
#if canImport(ObjectiveC)
import ObjectiveC
#endif
#if canImport(ScreenCaptureKit)
import ScreenCaptureKit
#endif
#if canImport(VideoToolbox)
import VideoToolbox
#endif
import SwiftUI

// MARK: - DLE3 Binary Framing (24-byte Big-Endian Header)

/// Codec identifier in the 24-byte `DLE3` Extended Display binary video frame header.
public enum SidecarVideoCodec: UInt8, CaseIterable, Codable, Sendable {
    case h264 = 0
    case hevc = 1

    public var wireName: String {
        switch self {
        case .h264: return "h264"
        case .hevc: return "hevc"
        }
    }

    public static func from(wireName: String) -> SidecarVideoCodec {
        switch wireName.lowercased() {
        case "hevc", "h265", "h.265": return .hevc
        default: return .h264
        }
    }
}

/// 24-byte big-endian binary header framing Annex-B H.265/HEVC or H.264 video frames over mTLS port `47927`.
public struct SidecarFrameHeader: Equatable, Sendable {
    public static let magic: UInt32 = 0x444C4533 // "DLE3"
    public static let byteCount: Int = 24
    public static let flagCodecConfig: UInt8 = 1 << 0
    public static let flagKeyframe: UInt8 = 1 << 1

    public let width: UInt16
    public let height: UInt16
    public let codec: SidecarVideoCodec
    public let flags: UInt8
    public let fps: UInt16
    public let ptsUs: Int64
    public let payloadLength: UInt32

    public init(
        width: UInt16,
        height: UInt16,
        codec: SidecarVideoCodec,
        flags: UInt8,
        fps: UInt16,
        ptsUs: Int64,
        payloadLength: UInt32
    ) {
        self.width = width
        self.height = height
        self.codec = codec
        self.flags = flags
        self.fps = fps
        self.ptsUs = ptsUs
        self.payloadLength = payloadLength
    }

    public func encode() -> Data {
        var data = Data(capacity: Self.byteCount)
        var magicBE = Self.magic.bigEndian
        var widthBE = width.bigEndian
        var heightBE = height.bigEndian
        var fpsBE = fps.bigEndian
        var ptsBE = ptsUs.bigEndian
        var lenBE = payloadLength.bigEndian

        withUnsafeBytes(of: &magicBE) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: &widthBE) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: &heightBE) { data.append(contentsOf: $0) }
        data.append(codec.rawValue)
        data.append(flags)
        withUnsafeBytes(of: &fpsBE) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: &ptsBE) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: &lenBE) { data.append(contentsOf: $0) }
        return data
    }

    public static func decode(from data: Data) -> SidecarFrameHeader? {
        guard data.count >= byteCount else { return nil }
        return data.withUnsafeBytes { raw -> SidecarFrameHeader? in
            let magic = UInt32(bigEndian: raw.loadUnaligned(fromByteOffset: 0, as: UInt32.self))
            guard magic == Self.magic else { return nil }
            let width = UInt16(bigEndian: raw.loadUnaligned(fromByteOffset: 4, as: UInt16.self))
            let height = UInt16(bigEndian: raw.loadUnaligned(fromByteOffset: 6, as: UInt16.self))
            let codecRaw = raw.loadUnaligned(fromByteOffset: 8, as: UInt8.self)
            guard let codec = SidecarVideoCodec(rawValue: codecRaw) else { return nil }
            let flags = raw.loadUnaligned(fromByteOffset: 9, as: UInt8.self)
            let fps = UInt16(bigEndian: raw.loadUnaligned(fromByteOffset: 10, as: UInt16.self))
            let ptsUs = Int64(bigEndian: raw.loadUnaligned(fromByteOffset: 12, as: Int64.self))
            let payloadLength = UInt32(bigEndian: raw.loadUnaligned(fromByteOffset: 20, as: UInt32.self))
            return SidecarFrameHeader(
                width: width,
                height: height,
                codec: codec,
                flags: flags,
                fps: fps,
                ptsUs: ptsUs,
                payloadLength: payloadLength
            )
        }
    }
}

// MARK: - CI-Safe Dynamic CGVirtualDisplay Loader (Zero Private SPI Linking)

public struct VirtualDisplaySpec: Equatable, Sendable {
    public let width: Int
    public let height: Int
    public let refreshRateHz: Int
    public let scaleFactor: Double
    public let name: String

    public init(
        width: Int = 1920,
        height: Int = 1080,
        refreshRateHz: Int = 60,
        scaleFactor: Double = 2.0,
        name: String = "DroidLink Sidecar Display"
    ) {
        self.width = max(640, min(3840, width))
        self.height = max(480, min(2400, height))
        self.refreshRateHz = refreshRateHz >= 100 ? 120 : 60
        self.scaleFactor = max(1.0, min(3.0, scaleFactor))
        self.name = name
    }
}

public enum VirtualDisplayLoadError: Error, Equatable, LocalizedError, Sendable {
    case frameworkUnavailable(String)
    case runtimeClassesMissing([String])
    case creationFailed(String)

    public var errorDescription: String? {
        switch self {
        case .frameworkUnavailable(let detail):
            return "Virtual Display unavailable: \(detail)"
        case .runtimeClassesMissing(let missing):
            return "macOS CGVirtualDisplay runtime classes unavailable (\(missing.joined(separator: ", "))). Extended display requires macOS 14+ with CoreGraphics virtual display support."
        case .creationFailed(let detail):
            return "Failed to initialize virtual display: \(detail)"
        }
    }
}

public struct VirtualDisplayHandle: @unchecked Sendable {
    public let displayID: CGDirectDisplayID
    public let width: Int
    public let height: Int
    public let refreshRateHz: Int
    fileprivate let retainedObject: AnyObject?

    public init(
        displayID: CGDirectDisplayID,
        width: Int,
        height: Int,
        refreshRateHz: Int,
        retainedObject: AnyObject? = nil
    ) {
        self.displayID = displayID
        self.width = width
        self.height = height
        self.refreshRateHz = refreshRateHz
        self.retainedObject = retainedObject
    }
}

/// Protocol abstracting dynamic `CGVirtualDisplay` creation so unit tests can verify fallback paths deterministically.
public protocol VirtualDisplayLoading: Sendable {
    func createVirtualDisplay(spec: VirtualDisplaySpec) -> Result<VirtualDisplayHandle, VirtualDisplayLoadError>
}

/// CI-safe dynamic loader using `dlopen` + `dlsym` + Objective-C runtime class lookup.
/// NEVER links against private `CGVirtualDisplay` headers or SPI symbols at compile time.
public final class CGVirtualDisplayDynamicLoader: VirtualDisplayLoading, @unchecked Sendable {
    public typealias FrameworkOpenProbe = @Sendable (String) -> UnsafeMutableRawPointer?
    public typealias ClassLookupProbe = @Sendable (String) -> AnyClass?

    private static let coreGraphicsPath = "/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics"
    private let openFramework: FrameworkOpenProbe
    private let lookupClass: ClassLookupProbe

    public init(
        openFramework: @escaping FrameworkOpenProbe = { path in
            dlopen(path, RTLD_LAZY | RTLD_LOCAL)
        },
        lookupClass: @escaping ClassLookupProbe = { className in
            NSClassFromString(className)
        }
    ) {
        self.openFramework = openFramework
        self.lookupClass = lookupClass
    }

    public func createVirtualDisplay(spec: VirtualDisplaySpec) -> Result<VirtualDisplayHandle, VirtualDisplayLoadError> {
        guard let cgHandle = openFramework(Self.coreGraphicsPath) else {
            return .failure(.frameworkUnavailable("CoreGraphics dynamic handle could not be opened."))
        }
        defer {
            // Only close handles we opened via the real system dlopen (non-sentinel pointers).
            if Int(bitPattern: cgHandle) > 0x1000 {
                dlclose(cgHandle)
            }
        }

        let requiredNames = [
            "CGVirtualDisplayDescriptor",
            "CGVirtualDisplaySettings",
            "CGVirtualDisplayMode",
            "CGVirtualDisplay"
        ]
        var resolvedClasses: [String: AnyClass] = [:]
        var missing: [String] = []
        for name in requiredNames {
            if let cls = lookupClass(name) {
                resolvedClasses[name] = cls
            } else {
                missing.append(name)
            }
        }
        guard missing.isEmpty,
              let descriptorCls = resolvedClasses["CGVirtualDisplayDescriptor"] as? NSObject.Type,
              let settingsCls = resolvedClasses["CGVirtualDisplaySettings"] as? NSObject.Type,
              let modeCls = resolvedClasses["CGVirtualDisplayMode"] as? NSObject.Type,
              let displayCls = resolvedClasses["CGVirtualDisplay"] else {
            return .failure(.runtimeClassesMissing(missing.isEmpty ? requiredNames : missing))
        }

        guard let msgSendPtr = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "objc_msgSend") else {
            return .failure(.creationFailed("Dynamic Objective-C message dispatch symbol unavailable."))
        }

        let descriptor = descriptorCls.init()
        descriptor.setValue(spec.name, forKey: "name")
        descriptor.setValue(NSNumber(value: spec.width), forKey: "maxPixelsWide")
        descriptor.setValue(NSNumber(value: spec.height), forKey: "maxPixelsHigh")
        descriptor.setValue(NSNumber(value: 0x444C), forKey: "vendorID")
        descriptor.setValue(NSNumber(value: 0x3100), forKey: "productID")
        descriptor.setValue(NSNumber(value: 1), forKey: "serialNum")
        let mmWidth = Double(spec.width) / (96.0 * spec.scaleFactor) * 25.4
        let mmHeight = Double(spec.height) / (96.0 * spec.scaleFactor) * 25.4
        descriptor.setValue(NSValue(size: NSSize(width: max(120, mmWidth), height: max(80, mmHeight))), forKey: "sizeInMillimeters")
        descriptor.setValue(DispatchQueue(label: "com.droidlink.sidecar.virtualdisplay"), forKey: "queue")

        typealias AllocFn = @convention(c) (AnyObject, Selector) -> AnyObject?
        typealias InitWithDescriptorFn = @convention(c) (AnyObject, Selector, AnyObject) -> AnyObject?
        typealias InitModeFn = @convention(c) (AnyObject, Selector, UInt, UInt, Double) -> AnyObject?
        typealias ApplySettingsFn = @convention(c) (AnyObject, Selector, AnyObject) -> Bool

        let allocFn = unsafeBitCast(msgSendPtr, to: AllocFn.self)
        let initDisplayFn = unsafeBitCast(msgSendPtr, to: InitWithDescriptorFn.self)
        let initModeFn = unsafeBitCast(msgSendPtr, to: InitModeFn.self)
        let applySettingsFn = unsafeBitCast(msgSendPtr, to: ApplySettingsFn.self)

        guard let allocatedDisplay = allocFn(displayCls as AnyObject, NSSelectorFromString("alloc")),
              let displayObj = initDisplayFn(allocatedDisplay, NSSelectorFromString("initWithDescriptor:"), descriptor) else {
            return .failure(.creationFailed("CGVirtualDisplay initWithDescriptor: returned nil (virtual display entitlement or window server unavailable)."))
        }

        let settings = settingsCls.init()
        settings.setValue(NSNumber(value: spec.scaleFactor >= 1.5 ? 1 : 0), forKey: "hiDPI")

        if let allocatedMode = allocFn(modeCls as AnyObject, NSSelectorFromString("alloc")),
           let modeObj = initModeFn(
            allocatedMode,
            NSSelectorFromString("initWithWidth:height:refreshRate:"),
            UInt(spec.width),
            UInt(spec.height),
            Double(spec.refreshRateHz)
           ) {
            settings.setValue([modeObj], forKey: "modes")
        }

        _ = applySettingsFn(displayObj, NSSelectorFromString("applySettings:"), settings)

        let rawID = (displayObj as? NSObject)?.value(forKey: "displayID") as? NSNumber
        let displayID = CGDirectDisplayID(rawID?.uint32Value ?? 0)
        guard displayID != 0 else {
            return .failure(.creationFailed("Virtual display returned invalid displayID 0."))
        }

        return .success(VirtualDisplayHandle(
            displayID: displayID,
            width: spec.width,
            height: spec.height,
            refreshRateHz: spec.refreshRateHz,
            retainedObject: displayObj
        ))
    }
}

// MARK: - Touch & Stylus Coordinate Projection

/// Pure coordinate projection & clamping engine mapping Sidecar multi-touch + stylus pressure/tilt
/// onto macOS virtual display bounds.
public enum SidecarTouchCoordinateMapper {
    public struct ProjectedStylusTouch: Equatable, Sendable {
        public let point: CGPoint
        public let pressure: Double
        public let tiltX: Double
        public let tiltY: Double
        public let isStylus: Bool

        public init(point: CGPoint, pressure: Double, tiltX: Double, tiltY: Double, isStylus: Bool) {
            self.point = point
            self.pressure = pressure
            self.tiltX = tiltX
            self.tiltY = tiltY
            self.isStylus = isStylus
        }
    }

    public static func project(
        payload: ExtDisplayTouchPayload,
        displayBounds: CGRect
    ) -> ProjectedStylusTouch {
        let clampedX = payload.normX.isFinite ? min(1.0, max(0.0, payload.normX)) : 0.5
        let clampedY = payload.normY.isFinite ? min(1.0, max(0.0, payload.normY)) : 0.5
        let clampedPressure = payload.pressure.isFinite ? min(1.0, max(0.0, payload.pressure)) : 1.0
        let clampedTiltX = payload.tiltX.isFinite ? min(1.0, max(-1.0, payload.tiltX)) : 0.0
        let clampedTiltY = payload.tiltY.isFinite ? min(1.0, max(-1.0, payload.tiltY)) : 0.0

        let px = Double(displayBounds.minX) + clampedX * max(0.0, Double(displayBounds.width) - 1.0)
        let py = Double(displayBounds.minY) + clampedY * max(0.0, Double(displayBounds.height) - 1.0)
        let tool = payload.toolType.lowercased()
        let isStylus = tool == "stylus" || tool == "apple_pencil" || tool == "pen"

        return ProjectedStylusTouch(
            point: CGPoint(x: px, y: py),
            pressure: clampedPressure,
            tiltX: clampedTiltX,
            tiltY: clampedTiltY,
            isStylus: isStylus
        )
    }
}

// MARK: - Hardware HEVC/H.265 VideoToolbox Encoder + ScreenCaptureKit Pipeline

#if canImport(ScreenCaptureKit) && canImport(VideoToolbox) && canImport(CoreMedia) && canImport(Network)
final class SidecarVideoPipeline: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private let captureQueue = DispatchQueue(label: "com.droidlink.sidecar.capture", qos: .userInteractive)
    private let networkQueue = DispatchQueue(label: "com.droidlink.sidecar.net", qos: .userInteractive)

    private var stream: SCStream?
    private var compressionSession: VTCompressionSession?
    private var listener: NWListener?
    private var clients: [ObjectIdentifier: NWConnection] = [:]
    private var clientAuthorizer: (@Sendable (NWConnection) -> Bool)?

    private var width: Int = 1920
    private var height: Int = 1080
    private var fps: Int = 60
    private var codec: SidecarVideoCodec = .hevc
    private var bitrateBps: Int = 14_000_000
    private var frameCountWindow: Int = 0
    private var lastFpsTimestamp: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()

    var onFpsSample: (@Sendable (Double) -> Void)?
    var onPipelineError: (@Sendable (String) -> Void)?
    var onClientCountChanged: (@Sendable (Int) -> Void)?

    func startStreamServer(
        keychain: DroidLinkKeychain,
        port: UInt16,
        requireTls13: Bool = false,
        clientAuthorizer: (@Sendable (NWConnection) -> Bool)? = nil
    ) -> Bool {
        lock.lock()
        self.clientAuthorizer = clientAuthorizer
        if listener != nil {
            lock.unlock()
            return true
        }
        lock.unlock()

        guard let identity = try? keychain.ensureIdentity(),
              let secIdentity = sec_identity_create(identity.secIdentity) else {
            onPipelineError?("mTLS identity unavailable for Sidecar stream server.")
            return false
        }

        let tls = DroidLinkSessionManager.makeTLSParameters(
            secIdentity: secIdentity,
            peerCertBox: nil,
            isServer: true
        )
        if requireTls13 {
            sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv13)
        }
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        let params = NWParameters(tls: tls, tcp: tcp)
        params.allowLocalEndpointReuse = true

        guard let nwPort = NWEndpoint.Port(rawValue: port),
              let nwListener = try? NWListener(using: params, on: nwPort) else {
            onPipelineError?("Unable to bind Sidecar mTLS stream listener on port \(port).")
            return false
        }

        nwListener.newConnectionHandler = { [weak self] conn in
            self?.acceptClient(conn)
        }
        nwListener.stateUpdateHandler = { [weak self] state in
            if case .failed(let err) = state {
                self?.onPipelineError?("Sidecar stream listener error: \(err.localizedDescription)")
            }
        }
        nwListener.start(queue: networkQueue)

        lock.lock()
        listener = nwListener
        lock.unlock()
        return true
    }

    func startCapture(
        displayID: CGDirectDisplayID,
        width: Int,
        height: Int,
        fps: Int,
        bitrateBps: Int,
        preferredCodec: SidecarVideoCodec,
        excludingWindowIDs: Set<CGWindowID> = []
    ) async -> Result<SidecarVideoCodec, Error> {
        stopCaptureOnly()

        let activeCodec = configureEncoder(
            width: width,
            height: height,
            fps: fps,
            bitrateBps: bitrateBps,
            preferredCodec: preferredCodec
        )
        guard let activeCodec else {
            return .failure(NSError(
                domain: "DroidLink.Sidecar",
                code: -101,
                userInfo: [NSLocalizedDescriptionKey: "Hardware VideoToolbox HEVC/H.264 encoder unavailable."]
            ))
        }

        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            guard let targetDisplay = content.displays.first(where: { $0.displayID == displayID }) ?? content.displays.last else {
                return .failure(NSError(
                    domain: "DroidLink.Sidecar",
                    code: -102,
                    userInfo: [NSLocalizedDescriptionKey: "Virtual display was not enumerated by ScreenCaptureKit."]
                ))
            }

            let excludedWindows = excludingWindowIDs.isEmpty
                ? []
                : content.windows.filter { excludingWindowIDs.contains($0.windowID) }
            let filter = SCContentFilter(display: targetDisplay, excludingWindows: excludedWindows)
            let config = SCStreamConfiguration()
            config.width = width
            config.height = height
            config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(max(30, fps)))
            config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            config.showsCursor = true
            config.queueDepth = 3

            let scStream = SCStream(filter: filter, configuration: config, delegate: self)
            try scStream.addStreamOutput(self, type: .screen, sampleHandlerQueue: captureQueue)
            try await scStream.startCapture()

            lock.lock()
            self.stream = scStream
            self.width = width
            self.height = height
            self.fps = fps
            self.codec = activeCodec
            self.bitrateBps = bitrateBps
            self.frameCountWindow = 0
            self.lastFpsTimestamp = CFAbsoluteTimeGetCurrent()
            lock.unlock()

            return .success(activeCodec)
        } catch {
            stopCaptureOnly()
            return .failure(error)
        }
    }

    func stopAll() {
        stopCaptureOnly()
        lock.lock()
        let activeListener = listener
        listener = nil
        clientAuthorizer = nil
        let activeClients = Array(clients.values)
        clients.removeAll()
        lock.unlock()

        activeListener?.cancel()
        activeClients.forEach { $0.cancel() }
        onClientCountChanged?(0)
    }

    private func stopCaptureOnly() {
        lock.lock()
        let currentStream = stream
        stream = nil
        let session = compressionSession
        compressionSession = nil
        lock.unlock()

        if let currentStream {
            Task { try? await currentStream.stopCapture() }
        }
        if let session {
            VTCompressionSessionInvalidate(session)
        }
    }

    private func acceptClient(_ conn: NWConnection) {
        let id = ObjectIdentifier(conn)
        conn.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.lock.lock()
                let authorizer = self.clientAuthorizer
                self.lock.unlock()
                if let authorizer, !authorizer(conn) {
                    conn.cancel()
                    return
                }
                self.lock.lock()
                self.clients[id] = conn
                let count = self.clients.count
                self.lock.unlock()
                self.onClientCountChanged?(count)
                self.requestImmediateKeyframe()
            case .failed, .cancelled:
                self.lock.lock()
                self.clients.removeValue(forKey: id)
                let count = self.clients.count
                self.lock.unlock()
                self.onClientCountChanged?(count)
            default:
                break
            }
        }
        conn.start(queue: networkQueue)
    }

    private func requestImmediateKeyframe() {
        lock.lock()
        guard let session = compressionSession else {
            lock.unlock()
            return
        }
        let currentFps = fps
        lock.unlock()
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: NSNumber(value: max(30, currentFps)))
    }

    private func configureEncoder(
        width: Int,
        height: Int,
        fps: Int,
        bitrateBps: Int,
        preferredCodec: SidecarVideoCodec
    ) -> SidecarVideoCodec? {
        let candidates: [(SidecarVideoCodec, CMVideoCodecType)] = preferredCodec == .hevc
            ? [(.hevc, kCMVideoCodecType_HEVC), (.h264, kCMVideoCodecType_H264)]
            : [(.h264, kCMVideoCodecType_H264), (.hevc, kCMVideoCodecType_HEVC)]

        for (candidateCodec, cmCodec) in candidates {
            var session: VTCompressionSession?
            let refcon = Unmanaged.passUnretained(self).toOpaque()
            let status = VTCompressionSessionCreate(
                allocator: kCFAllocatorDefault,
                width: Int32(width),
                height: Int32(height),
                codecType: cmCodec,
                encoderSpecification: nil,
                imageBufferAttributes: nil,
                compressedDataAllocator: nil,
                outputCallback: sidecarVideoToolboxOutputCallback,
                refcon: refcon,
                compressionSessionOut: &session
            )
            if status == noErr, let session {
                VTSessionSetProperty(session, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
                VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
                VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: NSNumber(value: fps))
                VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate, value: NSNumber(value: bitrateBps))
                VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: NSNumber(value: fps * 2))
                VTCompressionSessionPrepareToEncodeFrames(session)

                lock.lock()
                self.compressionSession = session
                self.codec = candidateCodec
                lock.unlock()
                return candidateCodec
            }
        }
        return nil
    }

    // MARK: SCStreamOutput & SCStreamDelegate

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen,
              CMSampleBufferIsValid(sampleBuffer),
              let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        lock.lock()
        guard let session = compressionSession else {
            lock.unlock()
            return
        }
        lock.unlock()

        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let duration = CMSampleBufferGetDuration(sampleBuffer)
        VTCompressionSessionEncodeFrame(
            session,
            imageBuffer: pixelBuffer,
            presentationTimeStamp: pts,
            duration: duration,
            frameProperties: nil,
            sourceFrameRefcon: nil,
            infoFlagsOut: nil
        )
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        onPipelineError?("ScreenCaptureKit stream stopped: \(error.localizedDescription)")
    }

    fileprivate func handleEncodedSampleBuffer(_ sampleBuffer: CMSampleBuffer) {
        guard let dataBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { return }

        lock.lock()
        let activeCodec = codec
        let currentW = UInt16(clamping: width)
        let currentH = UInt16(clamping: height)
        let currentFps = UInt16(clamping: fps)
        let activeClients = Array(clients.values)
        frameCountWindow += 1
        let now = CFAbsoluteTimeGetCurrent()
        let elapsed = now - lastFpsTimestamp
        var emittedFps: Double?
        if elapsed >= 1.0 {
            emittedFps = Double(frameCountWindow) / elapsed
            frameCountWindow = 0
            lastFpsTimestamp = now
        }
        lock.unlock()

        if let emittedFps {
            onFpsSample?(emittedFps)
        }
        guard !activeClients.isEmpty else { return }

        var isKeyframe = true
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[CFString: Any]],
           let first = attachments.first,
           let notSync = first[kCMSampleAttachmentKey_NotSync] as? Bool {
            isKeyframe = !notSync
        }

        var annexB = Data()
        let startCode = Data([0x00, 0x00, 0x00, 0x01])
        var flags: UInt8 = 0

        if isKeyframe, let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer) {
            flags |= SidecarFrameHeader.flagKeyframe
            let paramSets = extractParameterSets(formatDesc: formatDesc, codec: activeCodec)
            if !paramSets.isEmpty {
                flags |= SidecarFrameHeader.flagCodecConfig
                for ps in paramSets {
                    annexB.append(startCode)
                    annexB.append(ps)
                }
            }
        }

        var totalLen = 0
        var rawPtr: UnsafeMutablePointer<Int8>?
        guard CMBlockBufferGetDataPointer(
            dataBuffer,
            atOffset: 0,
            lengthAtOffsetOut: nil,
            totalLengthOut: &totalLen,
            dataPointerOut: &rawPtr
        ) == kCMBlockBufferNoErr, let rawPtr, totalLen > 4 else { return }

        var offset = 0
        while offset + 4 <= totalLen {
            var naluLenBE: UInt32 = 0
            memcpy(&naluLenBE, rawPtr.advanced(by: offset), 4)
            let naluLen = Int(UInt32(bigEndian: naluLenBE))
            offset += 4
            guard naluLen > 0, offset + naluLen <= totalLen else { break }
            annexB.append(startCode)
            annexB.append(Data(bytes: rawPtr.advanced(by: offset), count: naluLen))
            offset += naluLen
        }

        guard !annexB.isEmpty else { return }
        let ptsSeconds = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
        let ptsUs = ptsSeconds.isFinite ? Int64(ptsSeconds * 1_000_000.0) : Int64(Date().timeIntervalSince1970 * 1_000_000.0)
        let header = SidecarFrameHeader(
            width: currentW,
            height: currentH,
            codec: activeCodec,
            flags: flags,
            fps: currentFps,
            ptsUs: ptsUs,
            payloadLength: UInt32(clamping: annexB.count)
        )
        var packet = header.encode()
        packet.append(annexB)

        for conn in activeClients {
            conn.send(content: packet, completion: .idempotent)
        }
    }

    private func extractParameterSets(formatDesc: CMVideoFormatDescription, codec: SidecarVideoCodec) -> [Data] {
        var result: [Data] = []
        switch codec {
        case .hevc:
            var count: Int = 0
            let status = CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(
                formatDesc,
                parameterSetIndex: 0,
                parameterSetPointerOut: nil,
                parameterSetSizeOut: nil,
                parameterSetCountOut: &count,
                nalUnitHeaderLengthOut: nil
            )
            guard status == noErr, count > 0 else { return [] }
            for idx in 0..<count {
                var ptr: UnsafePointer<UInt8>?
                var size: Int = 0
                if CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(
                    formatDesc,
                    parameterSetIndex: idx,
                    parameterSetPointerOut: &ptr,
                    parameterSetSizeOut: &size,
                    parameterSetCountOut: nil,
                    nalUnitHeaderLengthOut: nil
                ) == noErr, let ptr, size > 0 {
                    result.append(Data(bytes: ptr, count: size))
                }
            }

        case .h264:
            var count: Int = 0
            let status = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                formatDesc,
                parameterSetIndex: 0,
                parameterSetPointerOut: nil,
                parameterSetSizeOut: nil,
                parameterSetCountOut: &count,
                nalUnitHeaderLengthOut: nil
            )
            guard status == noErr, count > 0 else { return [] }
            for idx in 0..<count {
                var ptr: UnsafePointer<UInt8>?
                var size: Int = 0
                if CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                    formatDesc,
                    parameterSetIndex: idx,
                    parameterSetPointerOut: &ptr,
                    parameterSetSizeOut: &size,
                    parameterSetCountOut: nil,
                    nalUnitHeaderLengthOut: nil
                ) == noErr, let ptr, size > 0 {
                    result.append(Data(bytes: ptr, count: size))
                }
            }
        }
        return result
    }
}

private func sidecarVideoToolboxOutputCallback(
    outputCallbackRefCon: UnsafeMutableRawPointer?,
    sourceFrameRefCon: UnsafeMutableRawPointer?,
    status: OSStatus,
    infoFlags: VTEncodeInfoFlags,
    sampleBuffer: CMSampleBuffer?
) {
    guard status == noErr, let outputCallbackRefCon, let sampleBuffer else { return }
    let pipeline = Unmanaged<SidecarVideoPipeline>.fromOpaque(outputCallbackRefCon).takeUnretainedValue()
    pipeline.handleEncodedSampleBuffer(sampleBuffer)
}
#endif

// MARK: - SidecarVirtualDisplayManager

/// `[FEAT-5]` Wireless Second Display ("Sidecar for Android Tablets, Foldables & iPad") on macOS.
/// Dynamically loads `CGVirtualDisplay` via `dlopen`/`NSClassFromString` (zero private SPI linking),
/// captures via `ScreenCaptureKit` + hardware HEVC/H.265 `VTCompressionSession` (60/120Hz),
/// streams `DLE3` frames over pinned mTLS 1.3 (`:47927`), and injects returning touch/stylus coordinates.
@MainActor
public final class SidecarVirtualDisplayManager: ObservableObject, DroidLinkFeatureModule {
    @Published public private(set) var isActive: Bool = false
    @Published public private(set) var activeSessionId: String?
    @Published public var selectedWidth: Int = 1920
    @Published public var selectedHeight: Int = 1080
    @Published public var selectedFps: Int = 60
    @Published public var preferredCodec: SidecarVideoCodec = .hevc
    @Published public var arrangementEdge: DisplayArrangementEdge = .right
    @Published public private(set) var liveFps: Double = 0
    @Published public private(set) var activeCodec: SidecarVideoCodec = .hevc
    @Published public private(set) var connectedClientsCount: Int = 0
    @Published public private(set) var statusText: String = "Standby"
    @Published public private(set) var statusError: String?
    @Published public private(set) var screenRecordingGranted: Bool = false
    @Published public private(set) var lastStylusTelemetry: String = "Touch & Stylus Ready"

    public let handledTypes: Set<MessageType> = [
        .extDisplayConfig,
        .extDisplayStatus,
        .extDisplayTouch
    ]

    public var targetDeviceIdProvider: (@MainActor () -> String?)?

    private weak var router: DroidLinkTransportRouter?
    private let keychain: DroidLinkKeychain
    private let displayLoader: VirtualDisplayLoading
    private let screenRecordingProbe: @Sendable () -> Bool
    private var virtualDisplayHandle: VirtualDisplayHandle?
    private var isMouseButtonDown: Bool = false
    #if canImport(ScreenCaptureKit) && canImport(VideoToolbox) && canImport(CoreMedia) && canImport(Network)
    private let pipeline = SidecarVideoPipeline()
    #endif

    public init(
        router: DroidLinkTransportRouter? = nil,
        keychain: DroidLinkKeychain = .shared,
        displayLoader: VirtualDisplayLoading = CGVirtualDisplayDynamicLoader(),
        screenRecordingProbe: @escaping @Sendable () -> Bool = { CGPreflightScreenCaptureAccess() }
    ) {
        self.router = router
        self.keychain = keychain
        self.displayLoader = displayLoader
        self.screenRecordingProbe = screenRecordingProbe
        self.screenRecordingGranted = screenRecordingProbe()
        wirePipelineCallbacks()
    }

    public func attach(router: DroidLinkTransportRouter) {
        self.router = router
    }

    @discardableResult
    public func refreshScreenRecordingPermission() -> Bool {
        let granted = screenRecordingProbe()
        screenRecordingGranted = granted
        return granted
    }

    public func startSession(
        deviceId: String? = nil,
        width: Int? = nil,
        height: Int? = nil,
        fps: Int? = nil,
        codec: SidecarVideoCodec? = nil
    ) async -> Bool {
        let targetId = deviceId ?? targetDeviceIdProvider?()
        let reqW = width ?? selectedWidth
        let reqH = height ?? selectedHeight
        let reqFps = (fps ?? selectedFps) >= 100 ? 120 : 60
        let reqCodec = codec ?? preferredCodec
        let sessionId = UUID().uuidString

        statusError = nil
        statusText = "Checking Screen Recording permission…"

        guard refreshScreenRecordingPermission() else {
            let msg = "Screen Recording permission is required for Extended Second Display. Grant access in System Settings → Privacy & Security → Screen & System Audio Recording."
            applyFailure(sessionId: sessionId, message: msg, targetDeviceId: targetId)
            return false
        }

        let spec = VirtualDisplaySpec(
            width: reqW,
            height: reqH,
            refreshRateHz: reqFps,
            scaleFactor: 2.0
        )
        let loadResult = displayLoader.createVirtualDisplay(spec: spec)
        let handle: VirtualDisplayHandle
        switch loadResult {
        case .success(let created):
            handle = created
        case .failure(let loadError):
            applyFailure(
                sessionId: sessionId,
                message: loadError.localizedDescription,
                targetDeviceId: targetId
            )
            return false
        }

        self.virtualDisplayHandle = handle
        self.activeSessionId = sessionId

        #if canImport(ScreenCaptureKit) && canImport(VideoToolbox) && canImport(CoreMedia) && canImport(Network)
        let streamPort = DroidLinkPorts.extendedDisplayStreamPort
        guard pipeline.startStreamServer(keychain: keychain, port: streamPort) else {
            virtualDisplayHandle = nil
            applyFailure(
                sessionId: sessionId,
                message: statusError ?? "Unable to start Sidecar mTLS stream listener on port \(streamPort).",
                targetDeviceId: targetId
            )
            return false
        }

        let bitrate = reqFps >= 100 ? 22_000_000 : 14_000_000
        let captureResult = await pipeline.startCapture(
            displayID: handle.displayID,
            width: handle.width,
            height: handle.height,
            fps: handle.refreshRateHz,
            bitrateBps: bitrate,
            preferredCodec: reqCodec
        )
        switch captureResult {
        case .success(let negotiatedCodec):
            activeCodec = negotiatedCodec
            isActive = true
            statusText = "Streaming \(handle.width)×\(handle.height) @ \(handle.refreshRateHz)Hz (\(negotiatedCodec.wireName.uppercased()))"
            statusError = nil

            let cfg = ExtDisplayConfigPayload(
                sessionId: sessionId,
                enabled: true,
                width: handle.width,
                height: handle.height,
                scaleFactor: spec.scaleFactor,
                fps: handle.refreshRateHz,
                bitrateBps: bitrate,
                streamPort: Int(streamPort),
                arrangementEdge: arrangementEdge,
                codec: negotiatedCodec.wireName
            )
            let status = ExtDisplayStatusPayload(
                sessionId: sessionId,
                active: true,
                actualWidth: handle.width,
                actualHeight: handle.height,
                actualFps: Double(handle.refreshRateHz),
                bitrateBps: bitrate,
                latencyMs: 0,
                message: statusText
            )
            if let router {
                try? await router.send(type: .extDisplayConfig, payload: cfg, toDeviceId: targetId)
                try? await router.send(type: .extDisplayStatus, payload: status, toDeviceId: targetId)
            }
            return true

        case .failure(let err):
            pipeline.stopAll()
            virtualDisplayHandle = nil
            applyFailure(
                sessionId: sessionId,
                message: "ScreenCaptureKit / HEVC pipeline fallback: \(err.localizedDescription)",
                targetDeviceId: targetId
            )
            return false
        }
        #else
        virtualDisplayHandle = nil
        applyFailure(
            sessionId: sessionId,
            message: "ScreenCaptureKit / VideoToolbox unavailable in this macOS build.",
            targetDeviceId: targetId
        )
        return false
        #endif
    }

    public func stopSession(notifyPeer: Bool = true) {
        let endedSessionId = activeSessionId
        let targetId = targetDeviceIdProvider?()
        #if canImport(ScreenCaptureKit) && canImport(VideoToolbox) && canImport(CoreMedia) && canImport(Network)
        pipeline.stopAll()
        #endif
        virtualDisplayHandle = nil
        activeSessionId = nil
        isActive = false
        liveFps = 0
        connectedClientsCount = 0
        isMouseButtonDown = false
        statusText = "Standby"

        if notifyPeer, let endedSessionId, let router {
            let offConfig = ExtDisplayConfigPayload(
                sessionId: endedSessionId,
                enabled: false,
                width: selectedWidth,
                height: selectedHeight,
                fps: selectedFps,
                streamPort: Int(DroidLinkPorts.extendedDisplayStreamPort),
                arrangementEdge: arrangementEdge,
                codec: activeCodec.wireName
            )
            let offStatus = ExtDisplayStatusPayload(
                sessionId: endedSessionId,
                active: false,
                message: "Stopped by Mac"
            )
            Task {
                try? await router.send(type: .extDisplayConfig, payload: offConfig, toDeviceId: targetId)
                try? await router.send(type: .extDisplayStatus, payload: offStatus, toDeviceId: targetId)
            }
        }
    }

    public func handle(envelope: RawWireEnvelope) async {
        switch envelope.type {
        case .extDisplayConfig:
            guard let config = try? envelope.decodePayload(ExtDisplayConfigPayload.self) else { return }
            if config.enabled {
                _ = await startSession(
                    deviceId: envelope.deviceId,
                    width: config.width,
                    height: config.height,
                    fps: config.fps,
                    codec: SidecarVideoCodec.from(wireName: config.codec)
                )
            } else {
                stopSession(notifyPeer: false)
            }

        case .extDisplayTouch:
            guard let touch = try? envelope.decodePayload(ExtDisplayTouchPayload.self) else { return }
            handleRemoteTouch(touch)

        case .extDisplayStatus:
            if let status = try? envelope.decodePayload(ExtDisplayStatusPayload.self), !status.active, isActive {
                stopSession(notifyPeer: false)
            }

        default:
            break
        }
    }

    public func handleRemoteTouch(_ touch: ExtDisplayTouchPayload) {
        guard isActive, let handle = virtualDisplayHandle else { return }
        if let activeSessionId, touch.sessionId != activeSessionId { return }

        let bounds = CGDisplayBounds(handle.displayID)
        let effectiveBounds = bounds.width > 0 && bounds.height > 0
            ? bounds
            : CGRect(x: 0, y: 0, width: handle.width, height: handle.height)
        let projected = SidecarTouchCoordinateMapper.project(payload: touch, displayBounds: effectiveBounds)

        if projected.isStylus {
            lastStylusTelemetry = String(
                format: "Stylus p=%.2f tilt=(%.2f, %.2f)",
                projected.pressure,
                projected.tiltX,
                projected.tiltY
            )
        } else {
            lastStylusTelemetry = "Touch (\(Int(projected.point.x)), \(Int(projected.point.y)))"
        }

        injectCGEvent(action: touch.action.lowercased(), projected: projected)
    }

    private func injectCGEvent(action: String, projected: SidecarTouchCoordinateMapper.ProjectedStylusTouch) {
        let eventType: CGEventType
        switch action {
        case "down":
            isMouseButtonDown = true
            eventType = .leftMouseDown
        case "move":
            eventType = isMouseButtonDown ? .leftMouseDragged : .mouseMoved
        case "hover":
            eventType = .mouseMoved
        case "up", "cancel":
            isMouseButtonDown = false
            eventType = .leftMouseUp
        default:
            return
        }

        guard let event = CGEvent(
            mouseEventSource: nil,
            mouseType: eventType,
            mouseCursorPosition: projected.point,
            mouseButton: .left
        ) else { return }

        if projected.isStylus {
            event.setDoubleValueField(.tabletEventPointPressure, value: projected.pressure)
            event.setDoubleValueField(.tabletEventTiltX, value: projected.tiltX)
            event.setDoubleValueField(.tabletEventTiltY, value: projected.tiltY)
        }
        event.post(tap: .cghidEventTap)
    }

    private func applyFailure(sessionId: String, message: String, targetDeviceId: String?) {
        isActive = false
        activeSessionId = nil
        statusText = "Unavailable"
        statusError = message

        if let router {
            let status = ExtDisplayStatusPayload(
                sessionId: sessionId,
                active: false,
                message: message
            )
            Task {
                try? await router.send(type: .extDisplayStatus, payload: status, toDeviceId: targetDeviceId)
            }
        }
    }

    private func wirePipelineCallbacks() {
        #if canImport(ScreenCaptureKit) && canImport(VideoToolbox) && canImport(CoreMedia) && canImport(Network)
        pipeline.onFpsSample = { [weak self] measured in
            Task { @MainActor [weak self] in
                self?.liveFps = measured
            }
        }
        pipeline.onPipelineError = { [weak self] msg in
            Task { @MainActor [weak self] in
                self?.statusError = msg
            }
        }
        pipeline.onClientCountChanged = { [weak self] count in
            Task { @MainActor [weak self] in
                self?.connectedClientsCount = count
            }
        }
        #endif
    }
}
#endif
