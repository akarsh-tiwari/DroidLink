import Foundation

/// One phone as reported by `adb devices -l`.
struct Device: Equatable, Identifiable {
    enum Connection: String { case usb = "USB", wifi = "Wi-Fi" }

    let serial: String
    let state: String
    let model: String?
    let connection: Connection

    var id: String { serial }
    var isReady: Bool { state == "device" }
    var displayName: String {
        model?.replacingOccurrences(of: "_", with: " ") ?? serial
    }
}

/// One phone that adb found on the local network with mDNS (Android 11+ wireless debugging).
struct MDNSService: Equatable {
    enum Kind { case pairing, connect }

    let name: String
    let kind: Kind
    let ip: String
    let port: Int
}

/// Phone battery status reported either via DroidLink Continuity WebSocket or `adb shell dumpsys battery`.
struct PhoneBattery: Equatable, Codable {
    var percent: Int
    var charging: Bool
    var full: Bool
    var temperature: Double?

    var isWarm: Bool { (temperature ?? 0) >= 40 }
    var isLow: Bool { percent <= 15 && !charging }

    init?(dumpsys text: String) {
        var values: [String: Int] = [:]
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2, let number = Int(parts[1]) { values[parts[0]] = number }
        }
        guard let level = values["level"] else { return nil }
        let scale = values["scale"].flatMap { $0 > 0 ? $0 : nil } ?? 100
        percent = max(0, min(100, Int((Double(level) * 100 / Double(scale)).rounded())))
        charging = values["status"] == 2
        full = values["status"] == 5
        temperature = values["temperature"].map { Double($0) / 10 }
    }

    init(percent: Int, charging: Bool, full: Bool = false, temperature: Double? = nil) {
        self.percent = max(0, min(100, percent))
        self.charging = charging
        self.full = full
        self.temperature = temperature
    }

    var menuLine: String {
        var text = (isLow ? "🪫" : "🔋") + " Phone battery: \(percent)%"
        if full { text += ", full" } else if charging { text += ", charging" }
        if isWarm, let temperature {
            text += " · 🌡 warm (\(Int(temperature.rounded())) °C)"
        }
        return text
    }

    var symbolName: String {
        if charging { return "battery.100percent.bolt" }
        switch percent {
        case 85...100: return "battery.100percent"
        case 60..<85:  return "battery.75percent"
        case 35..<60:  return "battery.50percent"
        case 15..<35:  return "battery.25percent"
        default:       return "battery.0percent"
        }
    }
}

/// Safe wrapper around `adb` using argument arrays only — never a shell string.
struct ADB {
    let executable: URL

    var environment: [String: String] {
        ProcessRunner.safeEnvironment(adbPath: executable.path)
    }

    func run(_ arguments: [String], timeout: TimeInterval = 10) async -> ProcessResult {
        await ProcessRunner.run(executable, arguments, environment: environment, timeout: timeout)
    }

    func runBlocking(_ arguments: [String], timeout: TimeInterval = 4) -> ProcessResult {
        ProcessRunner.runBlocking(executable, arguments, environment: environment, timeout: timeout)
    }

    func startServer() async {
        _ = await run(["start-server"], timeout: 10)
    }

    func ensureOwnServer() async {
        let status = await run(["server-status"], timeout: 10)
        if status.combinedOutput.contains("daemon started successfully") { return }
        guard status.succeeded else { return await startServer() }
        guard let path = ADB.serverPath(status.stdout), ADB.isDroidLinkHelper(path, ours: executable.path) else { return }
        _ = await run(["kill-server"], timeout: 10)
        await startServer()
    }

    static func serverPath(_ text: String) -> String? {
        for line in text.split(separator: "\n") where line.hasPrefix("executable_absolute_path:") {
            let value = line.dropFirst("executable_absolute_path:".count).trimmingCharacters(in: .whitespaces)
            return value.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        }
        return nil
    }

    static func isDroidLinkHelper(_ path: String, ours: String) -> Bool {
        path == ours || path.hasSuffix("/DroidLink.app/Contents/Helpers/adb")
            || path.hasSuffix("/Phone Mirror.app/Contents/Helpers/adb")
    }

    // MARK: Devices

    func devices() async -> [Device] {
        ADB.parseDevices(await run(["devices", "-l"], timeout: 5).stdout)
    }

    func devicesBlocking() -> [Device] {
        ADB.parseDevices(runBlocking(["devices", "-l"], timeout: 3).stdout)
    }

    static func parseDevices(_ text: String) -> [Device] {
        var result: [Device] = []
        for line in text.split(separator: "\n") {
            let fields = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard fields.count >= 2, !line.hasPrefix("List of"), !line.hasPrefix("*") else { continue }

            let serial = fields[0]
            guard Validation.isSafeSerial(serial) else { continue }

            let model = fields.first(where: { $0.hasPrefix("model:") }).map { String($0.dropFirst(6)) }
            result.append(Device(serial: serial, state: fields[1], model: model,
                                 connection: connectionType(for: serial)))
        }
        return result
    }

    static func ipAddress(ofSerial serial: String) -> String? {
        Validation.privateHostPort(serial)?.ip
    }

    static func connectionType(for serial: String) -> Device.Connection {
        if serial.contains("._adb-tls-connect._tcp") { return .wifi }
        let pieces = serial.split(separator: ":")
        if pieces.count == 2, Validation.parseIPv4(String(pieces[0])) != nil { return .wifi }
        return .usb
    }

    // MARK: USB Port Forwarding for DroidLink Continuity Protocol

    /// Forwards `127.0.0.1:<localPort>` on Mac to `tcp:<remotePort>` on the USB-attached Android phone
    /// so DroidLink's TLS WebSocket + TLS TCP File Stream travel directly over high-speed USB 2.0/3.0
    /// with zero Wi-Fi requirement.
    func forward(localPort: Int, remotePort: Int, serial: String) async -> Bool {
        guard Validation.isSafeSerial(serial),
              Validation.isValidPort(localPort),
              Validation.isValidPort(remotePort) else { return false }
        let result = await run(["-s", serial, "forward", "tcp:\(localPort)", "tcp:\(remotePort)"], timeout: 5)
        return result.succeeded
    }

    func removeForward(localPort: Int, serial: String) async {
        guard Validation.isSafeSerial(serial), Validation.isValidPort(localPort) else { return }
        _ = await run(["-s", serial, "forward", "--remove", "tcp:\(localPort)"], timeout: 4)
    }

    func removeForwardBlocking(localPort: Int, serial: String) {
        guard Validation.isSafeSerial(serial), Validation.isValidPort(localPort) else { return }
        _ = runBlocking(["-s", serial, "forward", "--remove", "tcp:\(localPort)"], timeout: 2)
    }

    /// Reverses `tcp:<remotePort>` on the Android device to `tcp:<localPort>` on the Mac
    /// so Android-initiated mTLS streams (e.g., Zero-ADB Mirror :47925, Virtual Webcam :47924)
    /// work seamlessly over `127.0.0.1` on USB Direct with zero Wi-Fi requirement.
    func reverse(remotePort: Int, localPort: Int, serial: String) async -> Bool {
        guard Validation.isSafeSerial(serial),
              Validation.isValidPort(remotePort),
              Validation.isValidPort(localPort) else { return false }
        let result = await run(["-s", serial, "reverse", "tcp:\(remotePort)", "tcp:\(localPort)"], timeout: 5)
        return result.succeeded
    }

    func removeReverse(remotePort: Int, serial: String) async {
        guard Validation.isSafeSerial(serial), Validation.isValidPort(remotePort) else { return }
        _ = await run(["-s", serial, "reverse", "--remove", "tcp:\(remotePort)"], timeout: 4)
    }

    // MARK: Awake, Screenshot, Battery, Apps

    func isAwake(serial: String) async -> Bool? {
        guard Validation.isSafeSerial(serial) else { return nil }
        let result = await run(["-s", serial, "shell", "dumpsys power | grep -m 1 mWakefulness="], timeout: 6)
        return ADB.parseAwake(result.stdout)
    }

    static func parseAwake(_ text: String) -> Bool? {
        guard let range = text.range(of: "mWakefulness=") else { return nil }
        let word = text[range.upperBound...].prefix { $0.isLetter }
        switch word {
        case "Awake", "Dreaming": return true
        case "Asleep", "Dozing":  return false
        default:                   return nil
        }
    }

    func screenshot(serial: String, into file: FileHandle) async -> String? {
        guard Validation.isSafeSerial(serial) else { return "Refused: unsafe device serial." }
        let result = await ProcessRunner.run(executable, ["-s", serial, "exec-out", "screencap", "-p"],
                                             environment: environment, timeout: 30, standardOutput: file)
        if result.timedOut { return "The phone took too long to send the screenshot." }
        return result.succeeded ? nil : (result.stderr.isEmpty ? "adb exited with code \(result.exitCode)." : result.stderr)
    }

    static let pngSignature = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

    func battery(serial: String) async -> PhoneBattery? {
        guard Validation.isSafeSerial(serial) else { return nil }
        return PhoneBattery(dumpsys: await run(["-s", serial, "shell", "dumpsys", "battery"], timeout: 5).stdout)
    }

    func openApp(_ package: String, serial: String) async -> String? {
        guard Validation.isSafeSerial(serial), Validation.isSafePackageName(package) else {
            return "Refused: invalid Android package identifier."
        }
        let result = await run(["-s", serial, "shell", "monkey", "-p", package,
                                "-c", "android.intent.category.LAUNCHER", "1"], timeout: 10)
        return ADB.appOpened(result.combinedOutput) && result.succeeded ? nil : result.combinedOutput
    }

    static func appOpened(_ output: String) -> Bool {
        output.contains("Events injected: 1") && !output.contains("aborted")
    }

    // MARK: Wireless Debugging & mDNS

    static func isPairedWireless(_ serial: String) -> Bool {
        if serial.contains("._adb-tls-connect._tcp") { return true }
        if let hostPort = Validation.privateHostPort(serial) { return hostPort.port != 5555 }
        return false
    }

    func mdnsServices() async -> [MDNSService] {
        ADB.parseMDNSServices(await run(["mdns", "services"], timeout: 5).stdout)
    }

    static func parseMDNSServices(_ text: String) -> [MDNSService] {
        var result: [MDNSService] = []
        for line in text.split(separator: "\n") {
            let fields = line.split(whereSeparator: { $0 == "\t" || $0 == " " }).map(String.init)
            guard fields.count >= 3, let type = fields.first(where: { $0.hasPrefix("_adb-tls-") }) else { continue }
            let kind: MDNSService.Kind
            if type.hasPrefix("_adb-tls-pairing._tcp") { kind = .pairing }
            else if type.hasPrefix("_adb-tls-connect._tcp") { kind = .connect }
            else { continue }
            let name = fields[0]
            guard name != type, Validation.isSafeServiceName(name),
                  let address = fields.last.flatMap(Validation.privateHostPort) else { continue }
            result.append(MDNSService(name: name, kind: kind, ip: address.ip, port: address.port))
        }
        return result
    }

    func pair(ip: String, port: Int, secret: String) async -> (ok: Bool, output: String) {
        guard Validation.isPrivateLANIPv4(ip), Validation.isValidPort(port) else {
            return (false, "Refused: \(ip):\(port) is not a private LAN address.")
        }
        guard Validation.isSafePairingSecret(secret) else { return (false, "Refused: invalid pairing code.") }
        let result = await run(["pair", "\(ip):\(port)", secret], timeout: 25)
        return (ADB.pairingWorked(result.combinedOutput), result.combinedOutput)
    }

    static func pairingWorked(_ output: String) -> Bool {
        output.contains("Successfully paired")
    }

    static func pairedName(_ output: String) -> String? {
        guard let start = output.range(of: "[guid=") else { return nil }
        let name = String(output[start.upperBound...].prefix { $0 != "]" })
        return Validation.isSafeServiceName(name) ? name : nil
    }

    static func wirelessDebuggingOff(serial: String) -> [String] {
        ["-s", serial, "shell", "settings", "put", "global", "adb_wifi_enabled", "0"]
    }

    func connect(ip: String, port: Int) async -> (ok: Bool, output: String) {
        guard Validation.isPrivateLANIPv4(ip), Validation.isValidPort(port) else {
            return (false, "Refused: \(ip):\(port) is not a private LAN address.")
        }
        let result = await run(["connect", "\(ip):\(port)"], timeout: 8)
        let text = result.combinedOutput.lowercased()
        let ok = text.contains("connected to") && !text.contains("failed") && !text.contains("unable")
            && !text.contains("cannot")
        return (ok, result.combinedOutput)
    }

    func wifiBand(serial: String) async -> WiFiBand? {
        let status = await run(["-s", serial, "shell", "cmd", "wifi", "status"], timeout: 5).stdout
        return ADB.parseWifiFrequency(status).flatMap(WiFiBand.init(frequencyMHz:))
    }

    static func parseWifiFrequency(_ text: String) -> Int? {
        guard text.contains("Wifi is connected") else { return nil }
        for field in text.split(whereSeparator: { $0 == "," || $0 == "\n" }) {
            let trimmed = field.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("Frequency:") {
                let digits = trimmed.dropFirst("Frequency:".count).drop { $0 == " " }.prefix { $0.isNumber }
                return Int(digits)
            }
        }
        return nil
    }

    func wifiIP(serial: String) async -> String? {
        let route = await run(["-s", serial, "shell", "ip", "route"], timeout: 5).stdout
        if let ip = ADB.parseIPFromRoute(route) { return ip }

        let addr = await run(["-s", serial, "shell", "ip", "-f", "inet", "addr", "show", "wlan0"], timeout: 5).stdout
        return ADB.parseIPFromAddr(addr)
    }

    static func parseIPFromRoute(_ text: String) -> String? {
        for line in text.split(separator: "\n") where line.contains("wlan") {
            let words = line.split(separator: " ").map(String.init)
            if let i = words.firstIndex(of: "src"), i + 1 < words.count,
               Validation.parseIPv4(words[i + 1]) != nil {
                return words[i + 1]
            }
        }
        return nil
    }

    static func parseIPFromAddr(_ text: String) -> String? {
        for line in text.split(separator: "\n") {
            let words = line.split(separator: " ").map(String.init)
            if let i = words.firstIndex(of: "inet"), i + 1 < words.count {
                let ip = String(words[i + 1].split(separator: "/")[0])
                if Validation.parseIPv4(ip) != nil { return ip }
            }
        }
        return nil
    }
}
