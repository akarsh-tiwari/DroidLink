import Darwin
import Foundation

/// Lock-free Single-Producer / Single-Consumer (SPSC) shared memory ring buffer matching
/// `DroidLinkAudioSharedRing.h` byte-for-byte.
///
/// The main DroidLink macOS app writes incoming Android microphone audio frames here,
/// and `DroidLinkAudio.driver` (loaded inside macOS `coreaudiod`) reads them in real time
/// into the `"DroidLink Virtual Mic"` CoreAudio input device.
public final class SharedMicRingBuffer: @unchecked Sendable {
    public static let defaultDirectory = "/tmp/com.droidlink.macos"
    public static let defaultPath = "/tmp/com.droidlink.macos/droidlink_virtual_mic.shm"
    public static let magic: UInt32 = 0x444C4D32 // "DLM2"
    public static let version: UInt32 = 2
    public static let sampleRate: UInt32 = 48_000
    public static let channels: UInt32 = 2
    public static let capacityFrames: Int = 48_000
    public static let headerBytes: Int = 64

    public static var totalByteSize: Int {
        headerBytes + (capacityFrames * Int(channels) * MemoryLayout<Float>.stride)
    }

    // Header field byte offsets matching DroidLinkMicSharedRing struct in C:
    private static let offsetMagic = 0
    private static let offsetVersion = 4
    private static let offsetSampleRate = 8
    private static let offsetChannels = 12
    private static let offsetCapacityFrames = 16
    private static let offsetIsStreaming = 20
    private static let offsetWriteFrameIdx = 24
    private static let offsetReadFrameIdx = 32
    private static let offsetLastWriteNs = 40

    private let shmPath: String
    private var fileDescriptor: Int32 = -1
    private var basePtr: UnsafeMutableRawPointer?
    private let lock = NSLock()

    public var isMapped: Bool {
        lock.lock()
        defer { lock.unlock() }
        return basePtr != nil
    }

    public init(path: String = SharedMicRingBuffer.defaultPath) {
        self.shmPath = path
    }

    deinit {
        close()
    }

    /// Creates (if needed) and memory-maps the shared ring buffer file with world-readable/writable
    /// permissions (`0666`) so the `_coreaudiod` daemon can map it for real-time audio reads.
    @discardableResult
    public func openOrCreate() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if basePtr != nil { return true }

        let parentDir = (shmPath as NSString).deletingLastPathComponent
        let fm = FileManager.default
        if !fm.fileExists(atPath: parentDir) {
            try? fm.createDirectory(atPath: parentDir, withIntermediateDirectories: true)
            chmod(parentDir, 0o777)
        }

        let fd = Darwin.open(shmPath, O_RDWR | O_CREAT, 0o666)
        guard fd >= 0 else { return false }
        fchmod(fd, 0o666)

        let totalBytes = Self.totalByteSize
        if ftruncate(fd, off_t(totalBytes)) != 0 {
            Darwin.close(fd)
            return false
        }

        guard let mapped = mmap(nil, totalBytes, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0),
              mapped != MAP_FAILED else {
            Darwin.close(fd)
            return false
        }

        fileDescriptor = fd
        basePtr = mapped

        let existingMagic = mapped.load(fromByteOffset: Self.offsetMagic, as: UInt32.self)
        let existingVersion = mapped.load(fromByteOffset: Self.offsetVersion, as: UInt32.self)
        if existingMagic != Self.magic || existingVersion != Self.version {
            memset(mapped, 0, totalBytes)
            mapped.storeBytes(of: Self.magic, toByteOffset: Self.offsetMagic, as: UInt32.self)
            mapped.storeBytes(of: Self.version, toByteOffset: Self.offsetVersion, as: UInt32.self)
            mapped.storeBytes(of: Self.sampleRate, toByteOffset: Self.offsetSampleRate, as: UInt32.self)
            mapped.storeBytes(of: Self.channels, toByteOffset: Self.offsetChannels, as: UInt32.self)
            mapped.storeBytes(of: UInt32(Self.capacityFrames), toByteOffset: Self.offsetCapacityFrames, as: UInt32.self)
            mapped.storeBytes(of: UInt32(0), toByteOffset: Self.offsetIsStreaming, as: UInt32.self)
            mapped.storeBytes(of: UInt64(0), toByteOffset: Self.offsetWriteFrameIdx, as: UInt64.self)
            mapped.storeBytes(of: UInt64(0), toByteOffset: Self.offsetReadFrameIdx, as: UInt64.self)
            mapped.storeBytes(of: UInt64(0), toByteOffset: Self.offsetLastWriteNs, as: UInt64.self)
            OSMemoryBarrier()
        }
        return true
    }

    public func close() {
        lock.lock()
        defer { lock.unlock() }
        if let ptr = basePtr {
            ptr.storeBytes(of: UInt32(0), toByteOffset: Self.offsetIsStreaming, as: UInt32.self)
            OSMemoryBarrier()
            munmap(ptr, Self.totalByteSize)
            basePtr = nil
        }
        if fileDescriptor >= 0 {
            Darwin.close(fileDescriptor)
            fileDescriptor = -1
        }
    }

    public func setStreaming(_ active: Bool) {
        lock.lock()
        defer { lock.unlock() }
        guard let ptr = basePtr else { return }
        ptr.storeBytes(of: UInt32(active ? 1 : 0), toByteOffset: Self.offsetIsStreaming, as: UInt32.self)
        OSMemoryBarrier()
    }

    public var isStreamingFlag: Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let ptr = basePtr else { return false }
        OSMemoryBarrier()
        return ptr.load(fromByteOffset: Self.offsetIsStreaming, as: UInt32.self) != 0
    }

    public var writeFrameIndex: UInt64 {
        lock.lock()
        defer { lock.unlock() }
        guard let ptr = basePtr else { return 0 }
        OSMemoryBarrier()
        return ptr.load(fromByteOffset: Self.offsetWriteFrameIdx, as: UInt64.self)
    }

    public var readFrameIndex: UInt64 {
        lock.lock()
        defer { lock.unlock() }
        guard let ptr = basePtr else { return 0 }
        OSMemoryBarrier()
        return ptr.load(fromByteOffset: Self.offsetReadFrameIdx, as: UInt64.self)
    }

    /// Writes 16-bit signed PCM audio (mono or stereo interleaved) from Android into the
    /// Float32 stereo shared-memory ring buffer, duplicating mono to L/R automatically.
    @discardableResult
    public func writePcm16(_ data: Data, inputChannels: Int = 1) -> Int {
        guard inputChannels == 1 || inputChannels == 2 else { return 0 }
        let sampleCount = data.count / MemoryLayout<Int16>.stride
        let frameCount = sampleCount / inputChannels
        guard frameCount > 0 else { return 0 }

        var floatStereo = [Float](repeating: 0, count: frameCount * 2)
        data.withUnsafeBytes { raw in
            let ptr = raw.bindMemory(to: Int16.self)
            if inputChannels == 1 {
                for f in 0..<frameCount {
                    let v = Float(ptr[f]) / 32768.0
                    floatStereo[f * 2] = v
                    floatStereo[f * 2 + 1] = v
                }
            } else {
                for f in 0..<frameCount {
                    floatStereo[f * 2] = Float(ptr[f * 2]) / 32768.0
                    floatStereo[f * 2 + 1] = Float(ptr[f * 2 + 1]) / 32768.0
                }
            }
        }
        return writeStereoFloatFrames(floatStereo)
    }

    /// Writes interleaved stereo Float32 samples into the ring buffer with full wrap-around safety.
    @discardableResult
    public func writeStereoFloatFrames(_ interleavedStereo: [Float]) -> Int {
        let frameCount = interleavedStereo.count / Int(Self.channels)
        guard frameCount > 0 else { return 0 }

        lock.lock()
        defer { lock.unlock() }
        guard let ptr = basePtr else { return 0 }

        let samplesBase = ptr.advanced(by: Self.headerBytes).assumingMemoryBound(to: Float.self)
        let writeIdx = ptr.load(fromByteOffset: Self.offsetWriteFrameIdx, as: UInt64.self)
        let cap = UInt64(Self.capacityFrames)

        for f in 0..<frameCount {
            let slot = Int((writeIdx + UInt64(f)) % cap)
            let dst = slot * 2
            let src = f * 2
            samplesBase[dst] = interleavedStereo[src]
            samplesBase[dst + 1] = interleavedStereo[src + 1]
        }

        let newWriteIdx = writeIdx + UInt64(frameCount)
        OSMemoryBarrier()
        ptr.storeBytes(of: newWriteIdx, toByteOffset: Self.offsetWriteFrameIdx, as: UInt64.self)
        ptr.storeBytes(of: UInt64(DispatchTime.now().uptimeNanoseconds), toByteOffset: Self.offsetLastWriteNs, as: UInt64.self)
        ptr.storeBytes(of: UInt32(1), toByteOffset: Self.offsetIsStreaming, as: UInt32.self)
        OSMemoryBarrier()
        return frameCount
    }

    /// Reads interleaved stereo Float32 frames from the ring buffer (mirroring the C HAL driver's
    /// read path — used both for diagnostics and deterministic unit testing).
    public func readStereoFloatFrames(frameCount: Int) -> [Float] {
        guard frameCount > 0 else { return [] }
        var out = [Float](repeating: 0, count: frameCount * Int(Self.channels))

        lock.lock()
        defer { lock.unlock() }
        guard let ptr = basePtr else { return out }

        OSMemoryBarrier()
        let streaming = ptr.load(fromByteOffset: Self.offsetIsStreaming, as: UInt32.self)
        let writeIdx = ptr.load(fromByteOffset: Self.offsetWriteFrameIdx, as: UInt64.self)
        var readIdx = ptr.load(fromByteOffset: Self.offsetReadFrameIdx, as: UInt64.self)

        guard streaming != 0 else {
            ptr.storeBytes(of: writeIdx, toByteOffset: Self.offsetReadFrameIdx, as: UInt64.self)
            return out
        }

        if writeIdx < readIdx { readIdx = writeIdx }
        var available = writeIdx - readIdx
        let cap = UInt64(Self.capacityFrames)
        if available > cap {
            readIdx = writeIdx - (cap / 4)
            available = writeIdx - readIdx
        }

        let toCopy = min(frameCount, Int(available))
        let samplesBase = ptr.advanced(by: Self.headerBytes).assumingMemoryBound(to: Float.self)
        for f in 0..<toCopy {
            let slot = Int((readIdx + UInt64(f)) % cap)
            let src = slot * 2
            let dst = f * 2
            out[dst] = samplesBase[src]
            out[dst + 1] = samplesBase[src + 1]
        }

        OSMemoryBarrier()
        ptr.storeBytes(of: readIdx + UInt64(toCopy), toByteOffset: Self.offsetReadFrameIdx, as: UInt64.self)
        OSMemoryBarrier()
        return out
    }
}
