import Foundation
import Testing
@testable @preconcurrency import DroidLink

@Test func trackpadBinaryCodecRoundTripsAllOpcodesAndRejectsMalformedPackets() {
    let packets: [TrackpadPacket] = [
        .move(seq: 1, dx: 14.5, dy: -6.25, flags: 1),
        .leftClick(seq: 2, clickCount: 2),
        .rightClick(seq: 3, clickCount: 1),
        .leftDown(seq: 4),
        .leftUp(seq: 5),
        .scroll(seq: 6, dx: -2.0, dy: 24.5, phase: 2),
        .pinchZoom(seq: 7, scaleDelta: 0.18),
        .keyEvent(seq: 8, macKeyCode: MacKeyCodes.keyC, modifiersMask: MacKeyModifiers.command.rawValue, isDown: true),
        .unicodeText(seq: 9, text: "DroidLink v2.5.0 ✓"),
        .mediaKey(seq: 10, nxKeyType: MacMediaKeys.playPause),
        .heartbeatPing(seq: 11, timestampMs: 1_750_000_123_456),
        .heartbeatPong(seq: 12, echoTimestampMs: 1_750_000_123_456)
    ]

    for original in packets {
        let encoded = TrackpadBinaryCodec.encode(original)
        #expect(encoded.first == TrackpadBinaryCodec.magic)
        let decoded = TrackpadBinaryCodec.decode(encoded)
        #expect(decoded == original)
    }

    // Reject empty, bad magic, truncated, and non-finite packets
    #expect(TrackpadBinaryCodec.decode(Data()) == nil)
    var badMagic = TrackpadBinaryCodec.encode(.move(seq: 1, dx: 1, dy: 2, flags: 0))
    badMagic[0] = 0xAA
    #expect(TrackpadBinaryCodec.decode(badMagic) == nil)
    #expect(TrackpadBinaryCodec.decode(badMagic.prefix(8)) == nil)
    #expect(TrackpadBinaryCodec.decode(TrackpadBinaryCodec.encode(.move(seq: 2, dx: .nan, dy: 1, flags: 0))) == nil)
}

@Test func reverseAudioCodecAndJitterBufferReorderAndCapOverflow() {
    let payload = Data([0x10, 0x20, 0x30, 0x40, 0x50, 0x60])
    let original = ReverseAudioPacket(
        codec: .opus,
        sequenceNumber: 12,
        ptsUs: 120_000,
        sampleRateHz: 48_000,
        channels: 2,
        flags: ReverseAudioPacketCodec.flagReset,
        payload: payload
    )

    let encoded = ReverseAudioPacketCodec.encode(original)
    #expect(encoded != nil)
    #expect(encoded!.count == ReverseAudioPacketCodec.headerSizeBytes + payload.count)
    #expect(ReverseAudioPacketCodec.decode(encoded!) == original)

    // Reject truncated and bad magic
    #expect(ReverseAudioPacketCodec.decode(encoded!.prefix(12)) == nil)
    var badMagic = encoded!
    badMagic[0] = 0x00
    #expect(ReverseAudioPacketCodec.decode(badMagic) == nil)

    // Jitter buffer priming, reordering, late drop, and overflow cap
    let jitter = AudioJitterBuffer(targetDepthPackets: 3, maxDepthPackets: 5)
    func makePkt(_ seq: Int32) -> ReverseAudioPacket {
        ReverseAudioPacket(
            codec: .opus,
            sequenceNumber: seq,
            ptsUs: Int64(seq) * 10_000,
            sampleRateHz: 48_000,
            channels: 2,
            flags: 0,
            payload: Data([UInt8(seq & 0xFF)])
        )
    }

    #expect(jitter.push(makePkt(2), arrivalTimeMs: 1_000))
    #expect(jitter.pop() == nil)
    #expect(jitter.push(makePkt(0), arrivalTimeMs: 1_025))
    #expect(jitter.pop() == nil)
    #expect(jitter.push(makePkt(1), arrivalTimeMs: 1_030))

    #expect(jitter.pop()?.sequenceNumber == 0)
    #expect(jitter.pop()?.sequenceNumber == 1)
    #expect(jitter.pop()?.sequenceNumber == 2)
    #expect(jitter.stats().jitterMs > 0)

    // Late packet dropped
    #expect(!jitter.push(makePkt(1), arrivalTimeMs: 1_045))
    #expect(jitter.stats().droppedLatePackets == 1)

    // Overflow drops oldest frames beyond maxDepth (5)
    for seq in Int32(10)...Int32(17) {
        #expect(jitter.push(makePkt(seq), arrivalTimeMs: 2_000 + Int64(seq) * 10))
    }
    let stats = jitter.stats()
    #expect(stats.bufferedPackets == 5)
    #expect(stats.overflowDrops == 3)
}

@Test func sharedMicRingBufferStreamsMonoPcm16HandlesWrapAroundAndOutputsSilenceWhenStopped() {
    let tempPath = (NSTemporaryDirectory() as NSString)
        .appendingPathComponent("droidlink_virtual_mic_test_\(UUID().uuidString).shm")
    defer { try? FileManager.default.removeItem(atPath: tempPath) }

    let ring = SharedMicRingBuffer(path: tempPath)
    #expect(ring.openOrCreate())
    #expect(ring.isMapped)

    // Write 4 mono Int16 samples (0.5, -0.5, 0.25, -0.25)
    let monoSamples: [Int16] = [16384, -16384, 8192, -8192]
    let pcmData = monoSamples.withUnsafeBytes { Data($0) }
    let written = ring.writePcm16(pcmData, inputChannels: 1)
    #expect(written == 4)
    #expect(ring.isStreamingFlag)

    let stereoOut = ring.readStereoFloatFrames(frameCount: 4)
    #expect(stereoOut.count == 8)
    #expect(abs(stereoOut[0] - 0.5) < 0.001)
    #expect(abs(stereoOut[1] - 0.5) < 0.001)
    #expect(abs(stereoOut[2] + 0.5) < 0.001)
    #expect(abs(stereoOut[3] + 0.5) < 0.001)

    // Test wrap-around across the 48,000-frame ring capacity boundary
    let chunkFrames = 12_000
    let chunk = [Float](repeating: 0.25, count: chunkFrames * 2)
    for _ in 0..<5 {
        #expect(ring.writeStereoFloatFrames(chunk) == chunkFrames)
        let drained = ring.readStereoFloatFrames(frameCount: chunkFrames)
        #expect(drained.count == chunkFrames * 2)
        #expect(abs(drained.last! - 0.25) < 0.0001)
    }
    #expect(ring.writeFrameIndex > UInt64(SharedMicRingBuffer.capacityFrames))

    // Stopping stream forces zero-filled silence
    ring.setStreaming(false)
    let silence = ring.readStereoFloatFrames(frameCount: 8)
    #expect(silence.allSatisfy { $0 == 0.0 })

    ring.close()
    #expect(!ring.isMapped)
}

@Test func proximityAutoLockKalmanStateMachineAndUnlockCryptoWorkEndToEnd() {
    // 1. Kalman + moving average spike damping
    let filter = RssiKalmanFilter()
    var estimate = 0.0
    for _ in 0..<8 {
        estimate = filter.update(rawRssiDbm: -54)
    }
    #expect(estimate > -56.0 && estimate < -52.0)
    #expect(filter.update(rawRssiDbm: -96) > -76.0)
    for _ in 0..<20 {
        estimate = filter.update(rawRssiDbm: -86)
    }
    #expect(estimate < -76.0)

    // 2. State machine away-grace -> lock -> return near -> unlock challenge
    let policy = ProximityLockPolicy(
        autoLockEnabled: true,
        autoUnlockEnabled: true,
        nearThresholdDbm: -58.0,
        farThresholdDbm: -76.0,
        awayGraceSeconds: 10,
        nearConfirmSeconds: 2,
        unlockCooldownSeconds: 15
    )
    let sm = ProximityLockStateMachine(initialPolicy: policy)
    #expect(sm.evaluate(filteredRssiDbm: -52.0, macScreenLocked: false, nowMs: 10_000).state == .present)
    let grace = sm.evaluate(filteredRssiDbm: -84.0, macScreenLocked: false, nowMs: 11_000)
    #expect(grace.state == .awayGrace)
    #expect(grace.awayCountdownSeconds == 10)
    let locked = sm.evaluate(filteredRssiDbm: -85.0, macScreenLocked: false, nowMs: 21_000)
    #expect(locked.state == .lockedAway)
    #expect(locked.action == .lockMac)

    #expect(sm.evaluate(filteredRssiDbm: -50.0, macScreenLocked: true, nowMs: 30_000).action == .none)
    let unlock = sm.evaluate(filteredRssiDbm: -50.0, macScreenLocked: true, nowMs: 32_100)
    #expect(unlock.state == .unlockPending)
    #expect(unlock.action == .issueUnlockChallenge)

    // 3. HMAC-SHA256 unlock challenge verification, replay & expiry protection
    let fpAndroid = String(repeating: "AA", count: 32)
    let fpMac = String(repeating: "BB", count: 32)
    let issuedAt: Int64 = 1_750_000_000_000
    let challenge = ProximityUnlockChallengePayload(
        challengeId: "mac-chal-1",
        nonceHex: "abcdef0123456789abcdef0123456789",
        macDeviceId: "mac-1",
        macName: "MacBook Pro",
        issuedAtMs: issuedAt,
        expiresAtMs: issuedAt + 30_000,
        requireBiometric: true
    )
    let sig = ProximityUnlockCrypto.signChallenge(
        challenge,
        biometricVerified: true,
        localFingerprint: fpAndroid,
        peerFingerprint: fpMac
    )
    let response = ProximityUnlockResponsePayload(
        challengeId: challenge.challengeId,
        approved: true,
        biometricVerified: true,
        hmacSignatureHex: sig,
        respondedAtMs: issuedAt + 1_000
    )
    var consumed: Set<String> = []
    #expect(!ProximityUnlockCrypto.verifyResponse(
        challenge: challenge,
        response: response,
        localFingerprint: fpMac,
        peerFingerprint: fpAndroid,
        consumedChallengeIds: &consumed,
        nowMs: issuedAt + 40_000
    ))
    #expect(ProximityUnlockCrypto.verifyResponse(
        challenge: challenge,
        response: response,
        localFingerprint: fpMac,
        peerFingerprint: fpAndroid,
        consumedChallengeIds: &consumed,
        nowMs: issuedAt + 1_500
    ))
    // Replay rejected
    #expect(!ProximityUnlockCrypto.verifyResponse(
        challenge: challenge,
        response: response,
        localFingerprint: fpMac,
        peerFingerprint: fpAndroid,
        consumedChallengeIds: &consumed,
        nowMs: issuedAt + 1_600
    ))
}

@Test func releaseVersion250PreservesWireProtocolVersion2AndPhase2Capabilities() {
    #expect(WhatsNewVersionStore.currentVersion == "2.5.0")
    #expect(DroidLinkPorts.protocolVersion == 2)
    #expect(DroidLinkProtocol.version == 2)
    #expect(DroidLinkPorts.trackpadUdpPort == 47928)
    #expect(DroidLinkPorts.reverseAudioPort == 47929)
    #expect(DroidLinkProtocol.Capability.defaultV2.contains(DroidLinkProtocol.Capability.wirelessTrackpadV2))
    #expect(DroidLinkProtocol.Capability.defaultV2.contains(DroidLinkProtocol.Capability.reverseAudioV2))
    #expect(DroidLinkProtocol.Capability.defaultV2.contains(DroidLinkProtocol.Capability.nativeVirtualMicV2))
    #expect(DroidLinkProtocol.Capability.defaultV2.contains(DroidLinkProtocol.Capability.bleProximityAutoLockV2))
}
