import CoreVideo
import Foundation

/// Shared memory double-buffered frame ring IPC between the host `DroidLink.app`
/// and the `DroidLinkCameraExtension.systemextension` CoreMediaIO provider.
///
/// Uses an App Group container file (`group.com.droidlink.macos/droidlink_virtual_cam_v2.shm`)
/// with atomic sequence counter + double buffering (slot 0 / slot 1) so frames transfer
/// at up to 1080p60 with zero lock contention or partial-frame tearing.
public enum SharedCameraIPC {
    public static let appGroupIdentifier = "group.com.droidlink.macos"
    public static let extensionBundleIdentifier = "com.droidlink.macos.camera-extension"
    public static let sharedFileName = "droidlink_virtual_cam_v2.shm"
    public static let magic: UInt32 = 0x444C_4332 // "DLC2"
    public static let maxWidth: Int = 1920
    public static let maxHeight: Int = 1080
    public static let bytesPerPixel: Int = 4 // 32BGRA
    public static let maxFrameBytes: Int = maxWidth * maxHeight * bytesPerPixel
    public static let headerSize: Int = 64
    public static let totalMappedBytes: Int = headerSize + (maxFrameBytes * 2)

    public struct Header {
        public var magic: UInt32
        public var sequence: UInt64
        public var activeSlot: UInt32
        public var width: UInt32
        public var height: UInt32
        public var bytesPerRow: UInt32
        public var orientationDegrees: UInt32
        public var isStreaming: UInt32
        public var ptsNanoseconds: Int64
        public var payloadBytes: UInt32
        public var reserved0: UInt32
        public var reserved1: UInt64
    }

    public static func sharedFileURL() -> URL {
        if let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupIdentifier) {
            return container.appendingPathComponent(sharedFileName)
        }
        let fallbackDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("com.droidlink.macos", isDirectory: true)
        try? FileManager.default.createDirectory(at: fallbackDir, withIntermediateDirectories: true)
        return fallbackDir.appendingPathComponent(sharedFileName)
    }
}

/// Reader/writer over the memory-mapped shared camera frame buffer.
public final class SharedCameraFrameBridge: @unchecked Sendable {
    private let fileURL: URL
    private var fd: Int32 = -1
    private var mappedPtr: UnsafeMutableRawPointer?
    private let mappedLength = SharedCameraIPC.totalMappedBytes
    private var writeSequence: UInt64 = 0

    public init(fileURL: URL = SharedCameraIPC.sharedFileURL()) {
        self.fileURL = fileURL
        openAndMap()
    }

    deinit {
        closeMapping()
    }

    private func openAndMap() {
        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let rawFd = open(fileURL.path, O_RDWR | O_CREAT, S_IRUSR | S_IWUSR | S_IRGRP | S_IWGRP)
        guard rawFd >= 0 else { return }
        if ftruncate(rawFd, off_t(mappedLength)) != 0 {
            close(rawFd)
            return
        }
        let ptr = mmap(nil, mappedLength, PROT_READ | PROT_WRITE, MAP_SHARED, rawFd, 0)
        guard ptr != MAP_FAILED, let validPtr = ptr else {
            close(rawFd)
            return
        }
        self.fd = rawFd
        self.mappedPtr = validPtr
    }

    private func closeMapping() {
        if let ptr = mappedPtr {
            munmap(ptr, mappedLength)
            mappedPtr = nil
        }
        if fd >= 0 {
            close(fd)
            fd = -1
        }
    }

    /// Writes a decoded BGRA `CVPixelBuffer` into the inactive ring slot and atomically flips `activeSlot`.
    public func publish(pixelBuffer: CVPixelBuffer, orientationDegrees: Int, ptsNanoseconds: Int64) {
        guard let base = mappedPtr else { return }
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        let width = min(CVPixelBufferGetWidth(pixelBuffer), SharedCameraIPC.maxWidth)
        let height = min(CVPixelBufferGetHeight(pixelBuffer), SharedCameraIPC.maxHeight)
        let srcBytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let dstBytesPerRow = width * SharedCameraIPC.bytesPerPixel
        let payloadBytes = dstBytesPerRow * height
        guard width > 0, height > 0, payloadBytes <= SharedCameraIPC.maxFrameBytes,
              let srcBase = CVPixelBufferGetBaseAddress(pixelBuffer) else { return }

        writeSequence &+= 1
        let nextSlot = Int(writeSequence & 1)
        let slotOffset = SharedCameraIPC.headerSize + (nextSlot * SharedCameraIPC.maxFrameBytes)
        let dstPtr = base.advanced(by: slotOffset)

        if srcBytesPerRow == dstBytesPerRow {
            memcpy(dstPtr, srcBase, payloadBytes)
        } else {
            for row in 0..<height {
                memcpy(
                    dstPtr.advanced(by: row * dstBytesPerRow),
                    srcBase.advanced(by: row * srcBytesPerRow),
                    dstBytesPerRow
                )
            }
        }

        let header = SharedCameraIPC.Header(
            magic: SharedCameraIPC.magic,
            sequence: writeSequence,
            activeSlot: UInt32(nextSlot),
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
        base.storeBytes(of: header, as: SharedCameraIPC.Header.self)
    }

    public func markStopped() {
        guard let base = mappedPtr else { return }
        var hdr = base.load(as: SharedCameraIPC.Header.self)
        hdr.magic = SharedCameraIPC.magic
        hdr.isStreaming = 0
        hdr.sequence &+= 1
        base.storeBytes(of: hdr, as: SharedCameraIPC.Header.self)
    }

    /// Reads the latest published frame if streaming is active. Returns `nil` when in standby.
    public func readLatestFrame() -> (header: SharedCameraIPC.Header, bgraData: Data)? {
        guard let base = mappedPtr else { return nil }
        let hdr1 = base.load(as: SharedCameraIPC.Header.self)
        guard hdr1.magic == SharedCameraIPC.magic,
              hdr1.isStreaming == 1,
              hdr1.width > 0, hdr1.width <= UInt32(SharedCameraIPC.maxWidth),
              hdr1.height > 0, hdr1.height <= UInt32(SharedCameraIPC.maxHeight),
              hdr1.payloadBytes > 0, hdr1.payloadBytes <= UInt32(SharedCameraIPC.maxFrameBytes) else {
            return nil
        }

        let slot = Int(hdr1.activeSlot & 1)
        let slotOffset = SharedCameraIPC.headerSize + (slot * SharedCameraIPC.maxFrameBytes)
        let srcPtr = base.advanced(by: slotOffset)
        let data = Data(bytes: srcPtr, count: Int(hdr1.payloadBytes))

        let hdr2 = base.load(as: SharedCameraIPC.Header.self)
        guard hdr2.sequence == hdr1.sequence else { return nil }
        return (hdr1, data)
    }
}
