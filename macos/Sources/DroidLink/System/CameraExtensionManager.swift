import AVFoundation
import Combine
import CoreVideo
import Foundation
import SystemExtensions

/// Clear lifecycle states for the DroidLink CoreMediaIO Virtual Camera System Extension.
public enum CameraExtensionStatus: Equatable, Sendable {
    case notInstalled
    case pendingApproval
    case active
    case deactivating
    case failed(String)

    public var displayTitle: String {
        switch self {
        case .notInstalled: return "Not Installed"
        case .pendingApproval: return "Pending Approval"
        case .active: return "Active"
        case .deactivating: return "Deactivating…"
        case .failed(let msg): return "Error: \(msg)"
        }
    }

    public var displayLabel: String { displayTitle }
}

/// Manages installation, upgrade, and deactivation of `com.droidlink.macos.camera-extension`
/// via `OSSystemExtensionManager`, and writes decoded frames into the App Group shared memory IPC ring.
@MainActor
public final class CameraExtensionManager: NSObject, ObservableObject {
    nonisolated public static let extensionBundleId = "com.droidlink.macos.camera-extension"
    nonisolated public static let virtualCameraLocalizedName = "DroidLink Virtual Camera"

    @Published public private(set) var status: CameraExtensionStatus = .notInstalled
    @Published public private(set) var statusDetail: String = "Install the virtual camera extension so DroidLink appears in Zoom, Google Meet, Teams, and Photo Booth."

    private let frameIPC = HostSharedCameraIPC()

    public override init() {
        super.init()
        refreshInstalledState()
    }

    public func refreshInstalledState() {
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.external],
            mediaType: .video,
            position: .unspecified
        )
        let isPresent = discovery.devices.contains { $0.localizedName == Self.virtualCameraLocalizedName }
        if isPresent {
            status = .active
            statusDetail = "DroidLink Virtual Camera is active and selectable in Zoom, Meet, Teams, and Photo Booth."
        } else if status != .pendingApproval {
            status = .notInstalled
            statusDetail = "Install the virtual camera extension so DroidLink appears natively in video apps."
        }
    }

    public func activateExtension() {
        let request = OSSystemExtensionRequest.activationRequest(
            forExtensionWithIdentifier: Self.extensionBundleId,
            queue: .main
        )
        request.delegate = self
        statusDetail = "Requesting macOS System Extension activation…"
        OSSystemExtensionManager.shared.submitRequest(request)
    }

    public func deactivateExtension() {
        status = .deactivating
        let request = OSSystemExtensionRequest.deactivationRequest(
            forExtensionWithIdentifier: Self.extensionBundleId,
            queue: .main
        )
        request.delegate = self
        OSSystemExtensionManager.shared.submitRequest(request)
    }

    /// Publishes a decoded Android video frame into the shared-memory IPC ring read by `DroidLinkCameraExtension`.
    public nonisolated func publishFrame(pixelBuffer: CVPixelBuffer, orientationDegrees: Int, ptsNanoseconds: Int64) {
        frameIPC.publish(pixelBuffer: pixelBuffer, orientationDegrees: orientationDegrees, ptsNanoseconds: ptsNanoseconds)
    }

    public nonisolated func markStreamStopped() {
        frameIPC.markStopped()
    }
}

extension CameraExtensionManager: OSSystemExtensionRequestDelegate {
    nonisolated public func request(
        _ request: OSSystemExtensionRequest,
        actionForReplacingExtension existing: OSSystemExtensionProperties,
        withExtension ext: OSSystemExtensionProperties
    ) -> OSSystemExtensionRequest.ReplacementAction {
        return .replace
    }

    nonisolated public func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) {
        Task { @MainActor in
            self.status = .pendingApproval
            self.statusDetail = "Open System Settings → Privacy & Security and click Allow for DroidLink Virtual Camera."
        }
    }

    nonisolated public func request(
        _ request: OSSystemExtensionRequest,
        didFinishWithResult result: OSSystemExtensionRequest.Result
    ) {
        Task { @MainActor in
            switch result {
            case .completed:
                if self.status == .deactivating {
                    self.status = .notInstalled
                    self.statusDetail = "DroidLink Virtual Camera extension was uninstalled."
                } else {
                    self.status = .active
                    self.statusDetail = "DroidLink Virtual Camera is active in Zoom, Google Meet, Teams, and Photo Booth."
                }
            case .willCompleteAfterReboot:
                self.status = .pendingApproval
                self.statusDetail = "Reboot your Mac to finalize Camera Extension activation."
            @unknown default:
                self.refreshInstalledState()
            }
        }
    }

    nonisolated public func request(_ request: OSSystemExtensionRequest, didFailWithError error: Error) {
        Task { @MainActor in
            self.status = .failed(error.localizedDescription)
            self.statusDetail = "Activation failed: \(error.localizedDescription). Ensure DroidLink.app is in /Applications and signed with a Developer ID or development certificate."
        }
    }
}

/// Host-side shared-memory writer matching `SharedCameraFrameBridge` inside `DroidLinkCameraExtension`.
private final class HostSharedCameraIPC: @unchecked Sendable {
    private static let appGroupId = "group.com.droidlink.macos"
    private static let fileName = "droidlink_virtual_cam_v2.shm"
    private static let magic: UInt32 = 0x444C_4332
    private static let maxWidth = 1920
    private static let maxHeight = 1080
    private static let bytesPerPixel = 4
    private static let maxFrameBytes = maxWidth * maxHeight * bytesPerPixel
    private static let headerSize = 64
    private static let totalBytes = headerSize + (maxFrameBytes * 2)

    private struct Header {
        var magic: UInt32
        var sequence: UInt64
        var activeSlot: UInt32
        var width: UInt32
        var height: UInt32
        var bytesPerRow: UInt32
        var orientationDegrees: UInt32
        var isStreaming: UInt32
        var ptsNanoseconds: Int64
        var payloadBytes: UInt32
        var reserved0: UInt32
        var reserved1: UInt64
    }

    private let lock = NSLock()
    private var fd: Int32 = -1
    private var mappedPtr: UnsafeMutableRawPointer?
    private var sequence: UInt64 = 0

    init() {
        let url: URL
        if let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: Self.appGroupId) {
            url = container.appendingPathComponent(Self.fileName)
        } else {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("com.droidlink.macos", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            url = dir.appendingPathComponent(Self.fileName)
        }
        let rawFd = open(url.path, O_RDWR | O_CREAT, S_IRUSR | S_IWUSR | S_IRGRP | S_IWGRP)
        guard rawFd >= 0 else { return }
        if ftruncate(rawFd, off_t(Self.totalBytes)) != 0 {
            close(rawFd)
            return
        }
        let ptr = mmap(nil, Self.totalBytes, PROT_READ | PROT_WRITE, MAP_SHARED, rawFd, 0)
        guard ptr != MAP_FAILED, let validPtr = ptr else {
            close(rawFd)
            return
        }
        self.fd = rawFd
        self.mappedPtr = validPtr
    }

    deinit {
        if let ptr = mappedPtr { munmap(ptr, Self.totalBytes) }
        if fd >= 0 { close(fd) }
    }

    func publish(pixelBuffer: CVPixelBuffer, orientationDegrees: Int, ptsNanoseconds: Int64) {
        lock.lock()
        defer { lock.unlock() }
        guard let base = mappedPtr else { return }

        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        let width = min(CVPixelBufferGetWidth(pixelBuffer), Self.maxWidth)
        let height = min(CVPixelBufferGetHeight(pixelBuffer), Self.maxHeight)
        let srcBytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let dstBytesPerRow = width * Self.bytesPerPixel
        let payloadBytes = dstBytesPerRow * height
        guard width > 0, height > 0, payloadBytes <= Self.maxFrameBytes,
              let srcBase = CVPixelBufferGetBaseAddress(pixelBuffer) else { return }

        sequence &+= 1
        let slot = Int(sequence & 1)
        let offset = Self.headerSize + (slot * Self.maxFrameBytes)
        let dst = base.advanced(by: offset)
        if srcBytesPerRow == dstBytesPerRow {
            memcpy(dst, srcBase, payloadBytes)
        } else {
            for row in 0..<height {
                memcpy(dst.advanced(by: row * dstBytesPerRow), srcBase.advanced(by: row * srcBytesPerRow), dstBytesPerRow)
            }
        }
        let hdr = Header(
            magic: Self.magic,
            sequence: sequence,
            activeSlot: UInt32(slot),
            width: UInt32(width),
            height: UInt32(height),
            bytesPerRow: UInt32(dstBytesPerRow),
            orientationDegrees: UInt32(orientationDegrees),
            isStreaming: 1,
            ptsNanoseconds: ptsNanoseconds,
            payloadBytes: UInt32(payloadBytes),
            reserved0: 0,
            reserved1: 0
        )
        base.storeBytes(of: hdr, as: Header.self)
    }

    func markStopped() {
        lock.lock()
        defer { lock.unlock() }
        guard let base = mappedPtr else { return }
        var hdr = base.load(as: Header.self)
        hdr.magic = Self.magic
        hdr.isStreaming = 0
        hdr.sequence &+= 1
        base.storeBytes(of: hdr, as: Header.self)
    }
}
