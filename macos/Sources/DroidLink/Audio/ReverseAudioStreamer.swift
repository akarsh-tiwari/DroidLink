import AppKit
import AudioToolbox
import AVFoundation
import CoreGraphics
import CoreMedia
import Foundation
import Network
import ScreenCaptureKit
import SwiftUI

/// Native macOS 13+ System Audio Capture & Streamer (#9) using `ScreenCaptureKit` (`SCStream`).
///
/// Captures macOS system audio directly without third-party virtual audio drivers (no BlackHole/Soundflower),
/// encodes to low-latency Opus via `AudioConverter` (with automatic 48kHz stereo PCM16 fallback),
/// and streams compact UDP packets to Android's low-latency `AudioTrack` player.
@MainActor
public final class ReverseAudioStreamer: NSObject, ObservableObject, DroidLinkFeatureModule {
    @Published public private(set) var isStreaming: Bool = false
    @Published public private(set) var activeSessionId: String?
    @Published public private(set) var activeCodec: ReverseAudioCodecKind = .opus
    @Published public private(set) var screenCaptureGranted: Bool = false
    @Published public private(set) var packetsSent: UInt64 = 0
    @Published public private(set) var peerJitterMs: Double = 0.0
    @Published public private(set) var peerDroppedPackets: Int = 0
    @Published public private(set) var lastError: String?

    public let handledTypes: Set<MessageType> = [
        .reverseAudioStart,
        .reverseAudioStop,
        .reverseAudioConfig,
        .reverseAudioTelemetry
    ]

    private weak var router: DroidLinkTransportRouter?
    private var captureStream: SCStream?
    private var udpConnection: NWConnection?
    private var audioOutputHandler: ReverseAudioCaptureOutput?
    private let audioQueue = DispatchQueue(label: "com.droidlink.macos.reverseaudio", qos: .userInteractive)
    private var activePeerDeviceId: String?

    public init(router: DroidLinkTransportRouter? = nil) {
        self.router = router
        super.init()
        refreshScreenCapturePermission()
    }

    public func attach(router: DroidLinkTransportRouter) {
        self.router = router
    }

    @discardableResult
    public func refreshScreenCapturePermission() -> Bool {
        let granted = CGPreflightScreenCaptureAccess()
        screenCaptureGranted = granted
        return granted
    }

    public func requestScreenCapturePermissionGuided() {
        let granted = CGRequestScreenCaptureAccess()
        screenCaptureGranted = granted
        if !granted, let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    public func startStreaming(
        sessionId: String = UUID().uuidString,
        targetHost: String,
        targetPort: UInt16 = DroidLinkPorts.reverseAudioPort,
        preferredCodec: ReverseAudioCodecKind = .opus,
        peerDeviceId: String? = nil
    ) async {
        stopStreaming(notifyPeer: false)

        let granted = refreshScreenCapturePermission()
        guard granted else {
            lastError = "Grant Screen & System Audio Recording permission to stream Mac audio."
            if let peer = peerDeviceId {
                try? await router?.send(
                    type: .reverseAudioTelemetry,
                    payload: ReverseAudioTelemetryPayload(
                        sessionId: sessionId,
                        codec: preferredCodec.wireName,
                        screenCaptureGranted: false
                    ),
                    toDeviceId: peer
                )
            }
            return
        }

        guard let nwPort = NWEndpoint.Port(rawValue: targetPort) else {
            lastError = "Invalid UDP port \(targetPort)"
            return
        }

        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            guard let display = content.displays.first else {
                lastError = "No active macOS display available for ScreenCaptureKit audio capture."
                return
            }

            let ownBundleId = Bundle.main.bundleIdentifier
            let excludedApps = content.applications.filter { app in
                ownBundleId != nil && app.bundleIdentifier == ownBundleId
            }
            let filter = SCContentFilter(display: display, excludingApplications: excludedApps, exceptingWindows: [])

            let config = SCStreamConfiguration()
            config.capturesAudio = true
            config.excludesCurrentProcessAudio = true
            config.sampleRate = 48_000
            config.channelCount = 2
            // Minimal video stub since SCStream requires valid video dimensions; only .audio output is attached.
            config.width = 2
            config.height = 2
            config.minimumFrameInterval = CMTime(value: 1, timescale: 1)
            config.showsCursor = false

            let connection = NWConnection(host: NWEndpoint.Host(targetHost), port: nwPort, using: .udp)
            connection.start(queue: audioQueue)
            self.udpConnection = connection

            let output = ReverseAudioCaptureOutput(
                preferredCodec: preferredCodec,
                udpConnection: connection
            ) { [weak self] sentCount, resolvedCodec in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.packetsSent = sentCount
                    self.activeCodec = resolvedCodec
                }
            }
            self.audioOutputHandler = output

            let stream = SCStream(filter: filter, configuration: config, delegate: nil)
            try stream.addStreamOutput(output, type: .audio, sampleHandlerQueue: audioQueue)
            try await stream.startCapture()

            self.captureStream = stream
            self.activeSessionId = sessionId
            self.activePeerDeviceId = peerDeviceId
            self.activeCodec = output.effectiveCodec
            self.isStreaming = true
            self.lastError = nil

            try? await router?.send(
                type: .reverseAudioTelemetry,
                payload: ReverseAudioTelemetryPayload(
                    sessionId: sessionId,
                    codec: output.effectiveCodec.wireName,
                    sampleRateHz: 48_000,
                    channels: 2,
                    bitrateKbps: output.effectiveCodec == .opus ? 128 : 1536,
                    screenCaptureGranted: true
                ),
                toDeviceId: peerDeviceId
            )
        } catch {
            lastError = "ScreenCaptureKit audio failed: \(error.localizedDescription)"
            stopStreaming(notifyPeer: false)
        }
    }

    public func stopStreaming(notifyPeer: Bool = true) {
        let sid = activeSessionId
        let peer = activePeerDeviceId
        let streamToStop = captureStream
        captureStream = nil
        audioOutputHandler?.invalidate()
        audioOutputHandler = nil
        udpConnection?.cancel()
        udpConnection = nil
        activeSessionId = nil
        activePeerDeviceId = nil
        isStreaming = false

        if let streamToStop {
            Task {
                try? await streamToStop.stopCapture()
            }
        }

        if notifyPeer, let sid {
            Task {
                try? await router?.send(
                    type: .reverseAudioStop,
                    payload: ReverseAudioStopPayload(sessionId: sid, reason: "Stopped on Mac"),
                    toDeviceId: peer
                )
            }
        }
    }

    public func setMuted(_ muted: Bool) {
        audioOutputHandler?.setMuted(muted)
    }

    public func handle(envelope: RawWireEnvelope) async {
        switch envelope.type {
        case .reverseAudioStart:
            if let req = try? envelope.decodePayload(ReverseAudioStartPayload.self) {
                await startStreaming(
                    sessionId: req.sessionId,
                    targetHost: req.targetHost,
                    targetPort: UInt16(clamping: req.targetUdpPort),
                    preferredCodec: ReverseAudioCodecKind.fromWireName(req.preferredCodec),
                    peerDeviceId: envelope.deviceId
                )
            }

        case .reverseAudioStop:
            stopStreaming(notifyPeer: false)

        case .reverseAudioConfig:
            if let cfg = try? envelope.decodePayload(ReverseAudioConfigPayload.self), let muted = cfg.muted {
                audioOutputHandler?.setMuted(muted)
            }

        case .reverseAudioTelemetry:
            if let tel = try? envelope.decodePayload(ReverseAudioTelemetryPayload.self) {
                peerJitterMs = tel.jitterMs
                peerDroppedPackets = tel.droppedPackets
            }

        default:
            break
        }
    }
}

// MARK: - SCStreamOutput Audio Encoder & Packetizer

private final class ReverseAudioCaptureOutput: NSObject, SCStreamOutput, @unchecked Sendable {
    let effectiveCodec: ReverseAudioCodecKind
    private let udpConnection: NWConnection
    private let onTelemetry: (UInt64, ReverseAudioCodecKind) -> Void
    private var opusEncoder: LowLatencyOpusEncoder?
    private var sequenceNumber: Int32 = 0
    private var packetsSent: UInt64 = 0
    private var muted: Bool = false
    private var pcmRing: [Int16] = []
    private let frameSamplesPerChannel = 480 // 10ms @ 48kHz
    private let channels = 2
    private var invalidated = false

    init(
        preferredCodec: ReverseAudioCodecKind,
        udpConnection: NWConnection,
        onTelemetry: @escaping (UInt64, ReverseAudioCodecKind) -> Void
    ) {
        self.udpConnection = udpConnection
        self.onTelemetry = onTelemetry
        if preferredCodec == .opus, let encoder = LowLatencyOpusEncoder(sampleRate: 48_000, channels: 2, bitrate: 128_000) {
            self.opusEncoder = encoder
            self.effectiveCodec = .opus
        } else {
            self.opusEncoder = nil
            self.effectiveCodec = .pcm16
        }
        super.init()
    }

    func setMuted(_ muted: Bool) {
        self.muted = muted
    }

    func invalidate() {
        invalidated = true
        opusEncoder = nil
        pcmRing.removeAll(keepingCapacity: false)
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard !invalidated, type == .audio, sampleBuffer.isValid else { return }
        guard let interleaved = extractInterleavedInt16Stereo(from: sampleBuffer) else { return }

        if muted {
            pcmRing.append(contentsOf: repeatElement(Int16(0), count: interleaved.count))
        } else {
            pcmRing.append(contentsOf: interleaved)
        }

        let frameInterleavedSamples = frameSamplesPerChannel * channels // 960 Int16 samples = 1920 bytes
        let basePtsUs = Int64(CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sampleBuffer)) * 1_000_000.0)
        var frameOffset = 0

        while pcmRing.count >= frameInterleavedSamples {
            let chunk = Array(pcmRing.prefix(frameInterleavedSamples))
            pcmRing.removeFirst(frameInterleavedSamples)

            let framePtsUs = basePtsUs + Int64(frameOffset * 10_000)
            frameOffset += 1

            let payload: Data
            let codecUsed: ReverseAudioCodecKind
            if let opus = opusEncoder, let encoded = opus.encodeFrame(interleavedInt16: chunk) {
                payload = encoded
                codecUsed = .opus
            } else {
                payload = chunk.withUnsafeBytes { Data($0) }
                codecUsed = .pcm16
            }

            let flags: UInt8 = sequenceNumber == 0 ? ReverseAudioPacketCodec.flagReset : 0
            let packet = ReverseAudioPacket(
                codec: codecUsed,
                sequenceNumber: sequenceNumber,
                ptsUs: framePtsUs,
                sampleRateHz: 48_000,
                channels: channels,
                flags: flags,
                payload: payload
            )
            sequenceNumber &+= 1

            if let wire = ReverseAudioPacketCodec.encode(packet) {
                udpConnection.send(content: wire, completion: .idempotent)
                packetsSent += 1
                if packetsSent % 50 == 0 || packetsSent == 1 {
                    onTelemetry(packetsSent, codecUsed)
                }
            }
        }
    }

    private func extractInterleavedInt16Stereo(from sampleBuffer: CMSampleBuffer) -> [Int16]? {
        guard let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbdPtr = CMAudioFormatDescriptionGetStreamBasicDescription(formatDesc) else {
            return nil
        }
        let asbd = asbdPtr.pointee
        let numFrames = CMSampleBufferGetNumSamples(sampleBuffer)
        guard numFrames > 0 else { return nil }

        var blockBuffer: CMBlockBuffer?
        var audioBufferListSize = 0
        CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: &audioBufferListSize,
            bufferListOut: nil,
            bufferListSize: 0,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: 0,
            blockBufferOut: nil
        )
        guard audioBufferListSize > 0 else { return nil }

        let rawABL = UnsafeMutableRawPointer.allocate(
            byteCount: audioBufferListSize,
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { rawABL.deallocate() }
        let ablPtr = rawABL.assumingMemoryBound(to: AudioBufferList.self)

        let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: nil,
            bufferListOut: ablPtr,
            bufferListSize: audioBufferListSize,
            blockBufferAllocator: kCFAllocatorDefault,
            blockBufferMemoryAllocator: kCFAllocatorDefault,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
            blockBufferOut: &blockBuffer
        )
        guard status == noErr else { return nil }

        let buffers = UnsafeMutableAudioBufferListPointer(ablPtr)
        let isFloat = (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0
        let isNonInterleaved = (asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0

        var out = [Int16](repeating: 0, count: numFrames * 2)

        if isFloat && isNonInterleaved && buffers.count >= 2,
           let leftRaw = buffers[0].mData, let rightRaw = buffers[1].mData {
            let left = leftRaw.assumingMemoryBound(to: Float.self)
            let right = rightRaw.assumingMemoryBound(to: Float.self)
            for i in 0..<numFrames {
                out[i * 2] = Self.floatToInt16(left[i])
                out[i * 2 + 1] = Self.floatToInt16(right[i])
            }
            return out
        } else if isFloat && buffers.count >= 1, let raw = buffers[0].mData {
            let samples = raw.assumingMemoryBound(to: Float.self)
            let srcChannels = max(1, Int(asbd.mChannelsPerFrame))
            for i in 0..<numFrames {
                let l = Self.floatToInt16(samples[i * srcChannels])
                let r = srcChannels > 1 ? Self.floatToInt16(samples[i * srcChannels + 1]) : l
                out[i * 2] = l
                out[i * 2 + 1] = r
            }
            return out
        } else if !isFloat && asbd.mBitsPerChannel == 16 && buffers.count >= 1, let raw = buffers[0].mData {
            let samples = raw.assumingMemoryBound(to: Int16.self)
            let srcChannels = max(1, Int(asbd.mChannelsPerFrame))
            for i in 0..<numFrames {
                let l = samples[i * srcChannels]
                let r = srcChannels > 1 ? samples[i * srcChannels + 1] : l
                out[i * 2] = l
                out[i * 2 + 1] = r
            }
            return out
        }
        return nil
    }

    @inline(__always)
    private static func floatToInt16(_ value: Float) -> Int16 {
        let clamped = max(-1.0, min(1.0, value))
        return Int16(clamped * 32767.0)
    }
}

/// CoreAudio `AVAudioConverter` Opus encoder (48kHz stereo, 128 kbps).
private final class LowLatencyOpusEncoder {
    private let converter: AVAudioConverter
    private let inputFormat: AVAudioFormat
    private let outputFormat: AVAudioFormat

    init?(sampleRate: Double, channels: AVAudioChannelCount, bitrate: Int) {
        guard let inFmt = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: sampleRate,
            channels: channels,
            interleaved: true
        ) else { return nil }

        var outAsbd = AudioStreamBasicDescription(
            mSampleRate: sampleRate,
            mFormatID: kAudioFormatOpus,
            mFormatFlags: 0,
            mBytesPerPacket: 0,
            mFramesPerPacket: 480,
            mBytesPerFrame: 0,
            mChannelsPerFrame: channels,
            mBitsPerChannel: 0,
            mReserved: 0
        )
        guard let outFmt = AVAudioFormat(streamDescription: &outAsbd),
              let conv = AVAudioConverter(from: inFmt, to: outFmt) else {
            return nil
        }
        conv.bitRate = bitrate
        self.inputFormat = inFmt
        self.outputFormat = outFmt
        self.converter = conv
    }

    func encodeFrame(interleavedInt16: [Int16]) -> Data? {
        let frameCount = AVAudioFrameCount(interleavedInt16.count / Int(inputFormat.channelCount))
        guard let pcmBuffer = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: frameCount) else {
            return nil
        }
        pcmBuffer.frameLength = frameCount
        interleavedInt16.withUnsafeBytes { raw in
            if let dst = pcmBuffer.int16ChannelData?[0], let src = raw.baseAddress {
                memcpy(dst, src, raw.count)
            }
        }

        let compressedBuffer = AVAudioCompressedBuffer(
            format: outputFormat,
            packetCapacity: 1,
            maximumPacketSize: 1275
        )
        var consumed = false
        var error: NSError?
        let status = converter.convert(to: compressedBuffer, error: &error) { _, outStatus in
            if consumed {
                outStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            outStatus.pointee = .haveData
            return pcmBuffer
        }

        guard status != .error, error == nil, compressedBuffer.byteLength > 0 else {
            return nil
        }
        return Data(bytes: compressedBuffer.data, count: Int(compressedBuffer.byteLength))
    }
}

// MARK: - SwiftUI Reverse Audio Control Card

public struct ReverseAudioControlView: View {
    @ObservedObject var streamer: ReverseAudioStreamer
    let targetPhoneIp: String?
    let peerDeviceId: String?

    public init(streamer: ReverseAudioStreamer, targetPhoneIp: String?, peerDeviceId: String?) {
        self.streamer = streamer
        self.targetPhoneIp = targetPhoneIp
        self.peerDeviceId = peerDeviceId
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Reverse Audio (Mac Audio → Phone)", systemImage: "hifispeaker.2.fill")
                    .font(.headline)
                Spacer()
                Text(streamer.isStreaming ? "Streaming \(streamer.activeCodec.wireName.uppercased())" : "Standby")
                    .font(.caption.bold())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill((streamer.isStreaming ? Color.green : Color.secondary).opacity(0.18)))
                    .foregroundStyle(streamer.isStreaming ? .green : .secondary)
            }

            if !streamer.screenCaptureGranted {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text("Screen & System Audio Recording permission is required to capture macOS audio natively (zero third-party drivers).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Grant Access") {
                        streamer.requestScreenCapturePermissionGuided()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }

            if let err = streamer.lastError {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            HStack(spacing: 12) {
                Text("Packets: \(streamer.packetsSent)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                if streamer.isStreaming {
                    Text(String(format: "Jitter: %.1f ms • Drops: %d", streamer.peerJitterMs, streamer.peerDroppedPackets))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if streamer.isStreaming {
                    Button("Stop Mac Audio", role: .destructive) {
                        streamer.stopStreaming(notifyPeer: true)
                    }
                    .buttonStyle(.bordered)
                } else {
                    Button("Stream Mac Audio to Phone") {
                        guard let ip = targetPhoneIp, !ip.isEmpty else { return }
                        Task {
                            await streamer.startStreaming(
                                targetHost: ip,
                                peerDeviceId: peerDeviceId
                            )
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled((targetPhoneIp ?? "").isEmpty)
                }
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color(nsColor: .controlBackgroundColor)))
        .onAppear { streamer.refreshScreenCapturePermission() }
    }
}
