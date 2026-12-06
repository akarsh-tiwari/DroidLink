import Foundation

/// Quality presets for scrcpy screen mirroring.
enum QualityPreset: String, CaseIterable, Identifiable {
    case auto, lowLatency, smooth, lowLag, best
    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto:       return "Auto (Best for Connection)"
        case .lowLatency: return "Low Latency (Wi-Fi)"
        case .smooth:     return "Smooth 60 fps (Wi-Fi)"
        case .lowLag:     return "Data Saver (Weak Wi-Fi)"
        case .best:       return "Lossless-Grade (USB)"
        }
    }

    var turnsAudioOff: Bool {
        switch self {
        case .lowLatency, .smooth, .lowLag: return true
        case .auto, .best:                  return false
        }
    }
}

struct StreamSettings {
    var label: String
    var arguments: [String]
    var codecOptions: String?
    var wantsHardwareEncoder = false

    static let cbr = "bitrate-mode:int=2"
    static let lowLatencyOptions = "bitrate-mode:int=2,priority:int=0,latency:int=1"

    static let best = StreamSettings(label: "Best (USB)", arguments: ["--max-fps=60"])

    static func lowLatency(bitRate: String = "4M", label: String = "Low latency (Wi-Fi)") -> StreamSettings {
        StreamSettings(label: label,
                       arguments: ["--video-codec=h264", "--max-size=800",
                                   "--video-bit-rate=\(bitRate)", "--max-fps=60"],
                       codecOptions: lowLatencyOptions,
                       wantsHardwareEncoder: true)
    }

    static let smooth = StreamSettings(label: "Smooth (Wi-Fi)",
                                       arguments: ["--max-size=1024", "--video-bit-rate=4M", "--max-fps=60"],
                                       codecOptions: cbr)

    static let dataSaver = StreamSettings(label: "Data saver (weak Wi-Fi)",
                                          arguments: ["--max-size=800", "--video-bit-rate=2M", "--max-fps=30"],
                                          codecOptions: cbr)

    func scrcpyArguments(hardwareEncoder: String?, safeMode: Bool) -> [String] {
        var result = arguments
        if !safeMode {
            if let codecOptions { result.append("--video-codec-options=\(codecOptions)") }
            if wantsHardwareEncoder, let hardwareEncoder, Validation.isSafeEncoderName(hardwareEncoder) {
                result.append("--video-encoder=\(hardwareEncoder)")
            }
        }
        return result
    }

    func usesEncoderTweaks(hardwareEncoder: String?) -> Bool {
        codecOptions != nil || (wantsHardwareEncoder && hardwareEncoder != nil)
    }
}

struct MirrorOptions: Equatable {
    static func basics(serial: String, deviceName: String? = nil) -> [String] {
        let cleanTitle = deviceName.map { "DroidLink — \($0)" } ?? "DroidLink"
        return ["-s", serial, "--window-title=\(cleanTitle)", "--no-terminal-title", "--force-adb-forward"]
    }

    var pocketMode = false
    var stayAwake = true
    var realKeyboard = false
    var audio = false
    var showFPS = false
    var overWiFi = false
    var alwaysOnTop = false
    var recordTo: String?
    var startApp: String?

    var arguments: [String] {
        var result: [String] = []
        if pocketMode {
            result += ["--turn-screen-off", "--keep-active", "--power-off-on-close"]
        }
        if stayAwake    { result.append("--stay-awake") }
        if realKeyboard { result.append("--keyboard=uhid") }
        if !audio       { result.append("--no-audio") }
        if showFPS      { result.append("--print-fps") }
        if overWiFi     { result.append("--no-mouse-hover") }
        if alwaysOnTop  { result.append("--always-on-top") }
        if let recordTo, recordTo.hasPrefix("/"), recordTo.hasSuffix(".mp4") { result.append("--record=\(recordTo)") }
        if let startApp, Validation.isSafePackageName(startApp) { result.append("--start-app=\(startApp)") }
        return result
    }
}

struct PhoneApp: Equatable, Identifiable {
    let name: String
    let package: String
    let builtIn: Bool
    var id: String { package }
}

enum ScrcpyOutput {

    static func hardwareH264Encoder(in text: String) -> String? {
        for line in text.split(separator: "\n") {
            guard line.contains("--video-codec=h264"), line.contains("(hw)"),
                  !line.contains("(alias"),
                  let range = line.range(of: "--video-encoder=") else { continue }
            let name = String(line[range.upperBound...].prefix { !$0.isWhitespace })
            if Validation.isSafeEncoderName(name) { return name }
        }
        return nil
    }

    static func fps(in line: String) -> (fps: Int, skipped: Int)? {
        guard let marker = line.range(of: " fps") else { return nil }
        let digits = line[..<marker.lowerBound].reversed().prefix { $0.isNumber }
        guard !digits.isEmpty, let fps = Int(String(digits.reversed())) else { return nil }

        var skipped = 0
        if let open = line.range(of: "(+"),
           let close = line.range(of: " frames skipped", range: open.upperBound..<line.endIndex) {
            skipped = Int(line[open.upperBound..<close.lowerBound]) ?? 0
        }
        return (fps, skipped)
    }

    static func apps(in text: String) -> [PhoneApp] {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\r")) }
        guard let start = lines.firstIndex(where: { $0.contains("List of apps:") }) else { return [] }

        var apps: [PhoneApp] = []
        var waiting: (name: String, builtIn: Bool)?
        for line in lines[(start + 1)...] {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix(" * ") || line.hasPrefix(" - ") {
                let builtIn = line.hasPrefix(" * ")
                let rest = String(line.dropFirst(3))
                if let gap = rest.range(of: "  ", options: .backwards) {
                    let package = rest[gap.upperBound...].trimmingCharacters(in: .whitespaces)
                    let name = rest[..<gap.lowerBound].trimmingCharacters(in: .whitespaces)
                    if Validation.isSafePackageName(package), !name.isEmpty {
                        apps.append(PhoneApp(name: name, package: package, builtIn: builtIn))
                        waiting = nil
                        continue
                    }
                }
                waiting = (rest.trimmingCharacters(in: .whitespaces), builtIn)
            } else if let pending = waiting, line.hasPrefix("   "), Validation.isSafePackageName(trimmed) {
                apps.append(PhoneApp(name: pending.name.isEmpty ? trimmed : pending.name,
                                     package: trimmed, builtIn: pending.builtIn))
                waiting = nil
            } else if !trimmed.isEmpty {
                break
            }
        }
        var seen = Set<String>()
        return apps
            .filter { seen.insert($0.package).inserted }
            .sorted { ($0.builtIn ? 1 : 0, $0.name.lowercased()) < ($1.builtIn ? 1 : 0, $1.name.lowercased()) }
    }

    static func looksLikeEncoderError(_ text: String) -> Bool {
        let markers = ["Could not create video encoder", "Could not create default video encoder",
                       "Capture/encoding error", "MediaCodec", "IllegalArgumentException",
                       "IllegalStateException", "CodecException"]
        return markers.contains { text.contains($0) }
    }
}
