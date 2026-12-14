// Built with DroidLink by Vaibhav Tripathi.

import Foundation

/// macOS Carbon/HIToolbox virtual key codes matching Android `MacKeyCodes`.
public enum MacKeyCodes {
    public static let keyA: UInt16 = 0
    public static let keyS: UInt16 = 1
    public static let keyZ: UInt16 = 6
    public static let keyX: UInt16 = 7
    public static let keyC: UInt16 = 8
    public static let keyV: UInt16 = 9
    public static let keyW: UInt16 = 13
    public static let keyT: UInt16 = 17
    public static let keyPlus: UInt16 = 24
    public static let keyMinus: UInt16 = 27
    public static let keyReturn: UInt16 = 36
    public static let keyTab: UInt16 = 48
    public static let keySpace: UInt16 = 49
    public static let keyDelete: UInt16 = 51
    public static let keyEscape: UInt16 = 53
    public static let keyLeftArrow: UInt16 = 123
    public static let keyRightArrow: UInt16 = 124
    public static let keyDownArrow: UInt16 = 125
    public static let keyUpArrow: UInt16 = 126
}

/// Compact modifier bitmask matching Android `MacKeyModifiers`.
public struct MacKeyModifiers: OptionSet, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }

    public static let shift   = MacKeyModifiers(rawValue: 1 << 0)
    public static let control = MacKeyModifiers(rawValue: 1 << 1)
    public static let option  = MacKeyModifiers(rawValue: 1 << 2)
    public static let command = MacKeyModifiers(rawValue: 1 << 3)
}

/// macOS `NX_KEYTYPE_*` media key constants matching Android `MacMediaKeys`.
public enum MacMediaKeys {
    public static let soundUp: UInt16 = 0
    public static let soundDown: UInt16 = 1
    public static let mute: UInt16 = 7
    public static let playPause: UInt16 = 16
    public static let next: UInt16 = 17
    public static let previous: UInt16 = 18
}

/// Compact binary packets for sub-15ms wireless trackpad & keyboard control.
public enum TrackpadPacket: Equatable, Sendable {
    case move(seq: Int32, dx: Float, dy: Float, flags: UInt8)
    case leftClick(seq: Int32, clickCount: UInt8)
    case rightClick(seq: Int32, clickCount: UInt8)
    case leftDown(seq: Int32)
    case leftUp(seq: Int32)
    case scroll(seq: Int32, dx: Float, dy: Float, phase: UInt8)
    case pinchZoom(seq: Int32, scaleDelta: Float)
    case keyEvent(seq: Int32, macKeyCode: UInt16, modifiersMask: UInt32, isDown: Bool)
    case unicodeText(seq: Int32, text: String)
    case mediaKey(seq: Int32, nxKeyType: UInt16)
    case heartbeatPing(seq: Int32, timestampMs: Int64)
    case heartbeatPong(seq: Int32, echoTimestampMs: Int64)
}

/// Byte-for-byte compact binary codec matching Android `TrackpadBinaryCodec` and macOS `WirelessTrackpadReceiver`.
public enum TrackpadBinaryCodec {
    public static let magic: UInt8 = 0xD2
    public static let maxUnicodeBytes: Int = 512

    public static let opMove: UInt8 = 0x01
    public static let opLeftClick: UInt8 = 0x02
    public static let opRightClick: UInt8 = 0x03
    public static let opLeftDown: UInt8 = 0x04
    public static let opLeftUp: UInt8 = 0x05
    public static let opScroll: UInt8 = 0x06
    public static let opPinchZoom: UInt8 = 0x07
    public static let opKeyEvent: UInt8 = 0x08
    public static let opUnicodeText: UInt8 = 0x09
    public static let opMediaKey: UInt8 = 0x0A
    public static let opHeartbeatPing: UInt8 = 0x0B
    public static let opHeartbeatPong: UInt8 = 0x0C

    public static func encode(_ packet: TrackpadPacket) -> Data {
        var data = Data()
        data.append(magic)

        func appendBE<T: FixedWidthInteger>(_ v: T) {
            var be = v.bigEndian
            withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
        }
        func appendFloatBE(_ v: Float) {
            appendBE(v.bitPattern)
        }

        switch packet {
        case .move(let seq, let dx, let dy, let flags):
            data.append(opMove)
            appendBE(seq)
            appendFloatBE(dx)
            appendFloatBE(dy)
            data.append(flags)
        case .leftClick(let seq, let clicks):
            data.append(opLeftClick)
            appendBE(seq)
            data.append(min(max(clicks, 1), 3))
        case .rightClick(let seq, let clicks):
            data.append(opRightClick)
            appendBE(seq)
            data.append(min(max(clicks, 1), 2))
        case .leftDown(let seq):
            data.append(opLeftDown)
            appendBE(seq)
        case .leftUp(let seq):
            data.append(opLeftUp)
            appendBE(seq)
        case .scroll(let seq, let dx, let dy, let phase):
            data.append(opScroll)
            appendBE(seq)
            appendFloatBE(dx)
            appendFloatBE(dy)
            data.append(phase)
        case .pinchZoom(let seq, let delta):
            data.append(opPinchZoom)
            appendBE(seq)
            appendFloatBE(delta)
        case .keyEvent(let seq, let keyCode, let mods, let isDown):
            data.append(opKeyEvent)
            appendBE(seq)
            appendBE(keyCode)
            appendBE(mods)
            data.append(isDown ? 1 : 0)
        case .unicodeText(let seq, let text):
            let utf8 = Data(text.utf8.prefix(maxUnicodeBytes))
            data.append(opUnicodeText)
            appendBE(seq)
            appendBE(UInt16(utf8.count))
            data.append(utf8)
        case .mediaKey(let seq, let nxKey):
            data.append(opMediaKey)
            appendBE(seq)
            appendBE(nxKey)
        case .heartbeatPing(let seq, let ts):
            data.append(opHeartbeatPing)
            appendBE(seq)
            appendBE(ts)
        case .heartbeatPong(let seq, let echoTs):
            data.append(opHeartbeatPong)
            appendBE(seq)
            appendBE(echoTs)
        }
        return data
    }

    public static func decode(_ data: Data) -> TrackpadPacket? {
        guard data.count >= 6 else { return nil }
        let base = data.startIndex
        guard data[base] == magic else { return nil }
        let op = data[base + 1]

        func readBE<T: FixedWidthInteger>(_ offset: Int, as type: T.Type) -> T {
            data.subdata(in: (base + offset)..<(base + offset + MemoryLayout<T>.size)).withUnsafeBytes {
                T(bigEndian: $0.loadUnaligned(as: T.self))
            }
        }
        func readFloatBE(_ offset: Int) -> Float {
            Float(bitPattern: readBE(offset, as: UInt32.self))
        }

        let seq = readBE(2, as: Int32.self)

        switch op {
        case opMove:
            guard data.count >= 15 else { return nil }
            let dx = readFloatBE(6)
            let dy = readFloatBE(10)
            guard dx.isFinite && dy.isFinite else { return nil }
            return .move(seq: seq, dx: dx, dy: dy, flags: data[base + 14])
        case opLeftClick:
            guard data.count >= 7 else { return nil }
            return .leftClick(seq: seq, clickCount: min(max(data[base + 6], 1), 3))
        case opRightClick:
            guard data.count >= 7 else { return nil }
            return .rightClick(seq: seq, clickCount: min(max(data[base + 6], 1), 2))
        case opLeftDown:
            return .leftDown(seq: seq)
        case opLeftUp:
            return .leftUp(seq: seq)
        case opScroll:
            guard data.count >= 15 else { return nil }
            let dx = readFloatBE(6)
            let dy = readFloatBE(10)
            guard dx.isFinite && dy.isFinite else { return nil }
            return .scroll(seq: seq, dx: dx, dy: dy, phase: data[base + 14])
        case opPinchZoom:
            guard data.count >= 10 else { return nil }
            let delta = readFloatBE(6)
            guard delta.isFinite else { return nil }
            return .pinchZoom(seq: seq, scaleDelta: delta)
        case opKeyEvent:
            guard data.count >= 13 else { return nil }
            let keyCode = readBE(6, as: UInt16.self)
            let mods = readBE(8, as: UInt32.self)
            let isDown = data[base + 12] != 0
            return .keyEvent(seq: seq, macKeyCode: keyCode, modifiersMask: mods, isDown: isDown)
        case opUnicodeText:
            guard data.count >= 8 else { return nil }
            let len = Int(readBE(6, as: UInt16.self))
            guard len <= maxUnicodeBytes, data.count >= 8 + len else { return nil }
            let strData = data.subdata(in: (base + 8)..<(base + 8 + len))
            guard let text = String(data: strData, encoding: .utf8) else { return nil }
            return .unicodeText(seq: seq, text: text)
        case opMediaKey:
            guard data.count >= 8 else { return nil }
            return .mediaKey(seq: seq, nxKeyType: readBE(6, as: UInt16.self))
        case opHeartbeatPing:
            guard data.count >= 14 else { return nil }
            return .heartbeatPing(seq: seq, timestampMs: readBE(6, as: Int64.self))
        case opHeartbeatPong:
            guard data.count >= 14 else { return nil }
            return .heartbeatPong(seq: seq, echoTimestampMs: readBE(6, as: Int64.self))
        default:
            return nil
        }
    }
}

// MARK: - Virtual Webcam & Mic V2 Binary Framer (TCP port 47924)

/// Binary V2 media packet format matching macOS `VirtualAvBridge`:
/// `[0xD2][kind:1][flags:1][orientationDeg:2 BE][ptsUs:8 BE][len:4 BE][payload]`
public struct AvStreamV2Packet: Equatable, Sendable {
    public enum Kind: UInt8, Sendable {
        case videoH264AnnexB = 1
        case audioPcm48kMono = 2
    }

    public static let magic: UInt8 = 0xD2
    public static let headerLength: Int = 17
    public static let flagKeyframe: UInt8 = 0x01
    public static let flagCodecConfig: UInt8 = 0x02

    public let kind: Kind
    public let flags: UInt8
    public let orientationDegrees: UInt16
    public let ptsUs: Int64
    public let payload: Data

    public init(
        kind: Kind,
        flags: UInt8 = 0,
        orientationDegrees: UInt16 = 0,
        ptsUs: Int64,
        payload: Data
    ) {
        self.kind = kind
        self.flags = flags
        self.orientationDegrees = orientationDegrees
        self.ptsUs = ptsUs
        self.payload = payload
    }

    public func encode() -> Data {
        var out = Data(capacity: Self.headerLength + payload.count)
        out.append(Self.magic)
        out.append(kind.rawValue)
        out.append(flags)
        var rotBE = orientationDegrees.bigEndian
        withUnsafeBytes(of: &rotBE) { out.append(contentsOf: $0) }
        var ptsBE = ptsUs.bigEndian
        withUnsafeBytes(of: &ptsBE) { out.append(contentsOf: $0) }
        var lenBE = UInt32(payload.count).bigEndian
        withUnsafeBytes(of: &lenBE) { out.append(contentsOf: $0) }
        out.append(payload)
        return out
    }

    public static func decode(_ data: Data) -> AvStreamV2Packet? {
        guard data.count >= headerLength else { return nil }
        let base = data.startIndex
        guard data[base] == magic,
              let kind = Kind(rawValue: data[base + 1]) else { return nil }
        let flags = data[base + 2]
        let orientation = data.subdata(in: (base + 3)..<(base + 5)).withUnsafeBytes {
            UInt16(bigEndian: $0.loadUnaligned(as: UInt16.self))
        }
        let pts = data.subdata(in: (base + 5)..<(base + 13)).withUnsafeBytes {
            Int64(bigEndian: $0.loadUnaligned(as: Int64.self))
        }
        let length = Int(data.subdata(in: (base + 13)..<(base + 17)).withUnsafeBytes {
            UInt32(bigEndian: $0.loadUnaligned(as: UInt32.self))
        })
        guard data.count >= headerLength + length else { return nil }
        let payload = data.subdata(in: (base + headerLength)..<(base + headerLength + length))
        return AvStreamV2Packet(kind: kind, flags: flags, orientationDegrees: orientation, ptsUs: pts, payload: payload)
    }
}
