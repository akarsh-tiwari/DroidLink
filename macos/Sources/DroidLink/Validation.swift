import Foundation

/// Strict input validation for every IP address, port, serial, file path, package name,
/// certificate fingerprint, and protocol identifier before use in ADB, scrcpy, or DroidLink TLS.
enum Validation {

    static func parseIPv4(_ text: String) -> [Int]? {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }

        var octets: [Int] = []
        for part in parts {
            guard (1...3).contains(part.count),
                  part.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
            if part.count > 1 && part.first == "0" { return nil }
            guard let value = Int(part), (0...255).contains(value) else { return nil }
            octets.append(value)
        }
        return octets
    }

    static func isPrivateLANIPv4(_ text: String) -> Bool {
        guard let o = parseIPv4(text) else { return false }
        guard o[3] != 0 && o[3] != 255 else { return false }

        switch (o[0], o[1]) {
        case (10, _):         return true
        case (172, 16...31):  return true
        case (192, 168):      return true
        case (169, 254):      return (1...254).contains(o[2])
        default:              return false
        }
    }

    /// Used by DroidLink Continuity transport: private LAN IPv4 OR 127.0.0.1 (USB adb forward tunnel).
    static func isLoopbackOrPrivateLANIPv4(_ text: String) -> Bool {
        if text == "127.0.0.1" { return true }
        return isPrivateLANIPv4(text)
    }

    /// Direct Continuity peer IPv4 validator supporting private LAN, loopback USB tunnel, and
    /// Tailscale/Mesh VPN RFC 6598 CGNAT (`100.64.0.0/10`) strictly when `lanOnlyStrict == false`.
    static func isDirectContinuityPeerIPv4(_ text: String, lanOnlyStrict: Bool) -> Bool {
        if isLoopbackOrPrivateLANIPv4(text) { return true }
        if !lanOnlyStrict && MultiNetworkTransportManager.isTailscaleCgnatIp(text) {
            return true
        }
        return false
    }

    static func isValidPort(_ port: Int) -> Bool {
        port == 5555 || (1024...65535).contains(port)
    }

    static func privateHostPort(_ text: String) -> (ip: String, port: Int)? {
        let pieces = text.split(separator: ":", omittingEmptySubsequences: false)
        guard pieces.count == 2,
              let port = Int(pieces[1]),
              isValidPort(port),
              isPrivateLANIPv4(String(pieces[0])) else { return nil }
        return (String(pieces[0]), port)
    }

    static func isSafeSerial(_ serial: String) -> Bool {
        guard !serial.isEmpty, serial.count <= 128, !serial.hasPrefix("-") else { return false }
        let allowed = CharacterSet(charactersIn:
            "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._:-")
        return serial.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    static let phoneStorageRoot = "/sdcard"

    static func isSafeFileName(_ name: String) -> Bool {
        guard !name.isEmpty, name.utf8.count <= 255, name != ".", name != ".." else { return false }
        return !name.unicodeScalars.contains { $0 == "/" || $0 == "\\" || $0.value < 0x20 || $0.value == 0x7F }
    }

    static func isSafePhonePath(_ path: String) -> Bool {
        guard path.utf8.count <= 1024 else { return false }
        if path == phoneStorageRoot { return true }
        guard path.hasPrefix(phoneStorageRoot + "/") else { return false }
        let names = path.dropFirst(phoneStorageRoot.count + 1)
            .split(separator: "/", omittingEmptySubsequences: false)
        return names.allSatisfy { isSafeFileName(String($0)) }
    }

    static func isSafePackageName(_ name: String) -> Bool {
        guard name.utf8.count <= 255 else { return false }
        let parts = name.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 2 else { return false }
        return parts.allSatisfy { part in
            guard let first = part.unicodeScalars.first, first.isASCII, CharacterSet.letters.contains(first) else {
                return false
            }
            return part.unicodeScalars.allSatisfy { $0.isASCII && ($0 == "_" || CharacterSet.alphanumerics.contains($0)) }
        }
    }

    static func isPairingCode(_ code: String) -> Bool {
        code.count == 6 && code.allSatisfy { $0.isASCII && $0.isNumber }
    }

    static func isSafePairingSecret(_ secret: String) -> Bool {
        (6...64).contains(secret.count) && secret.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    static func isSafeServiceName(_ name: String) -> Bool {
        guard !name.isEmpty, name.utf8.count <= 63, !name.hasPrefix("-") else { return false }
        let allowed = CharacterSet(charactersIn:
            "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        return name.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    static func isSafeEncoderName(_ name: String) -> Bool {
        guard !name.isEmpty, name.count <= 100, !name.hasPrefix("-") else { return false }
        let allowed = CharacterSet(charactersIn:
            "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        return name.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    /// Validates a 64-character hexadecimal SHA-256 certificate or file digest.
    static func isValidSHA256Hex(_ hex: String) -> Bool {
        guard hex.count == 64 else { return false }
        return isHex(hex)
    }

    /// Validates a 16-to-64 character even-length hexadecimal SHA-256 fingerprint prefix (used in compact QR & beacons).
    static func isValidSHA256PrefixHex(_ hex: String) -> Bool {
        guard (16...64).contains(hex.count), hex.count % 2 == 0 else { return false }
        return isHex(hex)
    }

    private static func isHex(_ hex: String) -> Bool {
        hex.unicodeScalars.allSatisfy { scalar in
            (scalar.value >= 0x30 && scalar.value <= 0x39) ||
            (scalar.value >= 0x41 && scalar.value <= 0x46) ||
            (scalar.value >= 0x61 && scalar.value <= 0x66)
        }
    }

    /// Sanitizes relative folder paths for recursive folder transfers, stripping `..`, `.`, leading dots, and control chars.
    static func sanitizeRelativeFolder(_ raw: String?) -> String? {
        guard let raw, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let normalized = raw.replacingOccurrences(of: "\\", with: "/")
        let segments = normalized
            .split(separator: "/", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0 != "." && $0 != ".." }
            .prefix(8)
            .map { QuickShareInbound.cleanFileName($0) }
        return segments.isEmpty ? nil : segments.joined(separator: "/")
    }

    /// Validates a persistent device or message identifier (UUID or safe token, no path chars).
    static func isSafeIdentifier(_ id: String) -> Bool {
        guard (4...128).contains(id.count), !id.hasPrefix("-") else { return false }
        let allowed = CharacterSet(charactersIn:
            "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-:")
        return id.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    /// Validates HTTP/HTTPS URLs shared between devices (never file:// or javascript:).
    static func safeWebURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.utf8.count <= 4096,
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              let host = url.host, !host.isEmpty else { return nil }
        return url
    }
}
