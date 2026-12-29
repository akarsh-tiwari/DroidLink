// Built with DroidLink by Vaibhav Tripathi.
//
// droidlink-cli — Zero-network local CLI client for DroidLink v3.1.0 ([FEAT-9]).
// Communicates strictly over the local 0600 Unix-domain socket (ipc.sock) authenticated
// with the per-session bearer token (ipc.token).

import Foundation
#if canImport(Darwin)
import Darwin
#endif

private struct CliIpcRequest: Codable {
    let token: String
    let command: String
    var query: String? = nil
    var number: String? = nil
    var text: String? = nil
    var filePath: String? = nil
    var appPackage: String? = nil
    var actionName: String? = nil
}

private struct CliContactRecord: Codable {
    let name: String
    let phoneNumber: String
    let snippet: String?
}

private struct CliClipboardRecord: Codable {
    let entryId: String
    let preview: String
    let mimeType: String
}

private struct CliAppRecord: Codable {
    let packageName: String
    let appName: String
}

private struct CliStatusSnapshot: Codable {
    let version: String
    let connected: Bool
    let peerName: String?
    let peerDeviceId: String?
    let transport: String
    let mirrorActive: Bool
    let singleAppPackage: String?
}

private struct CliIpcResponse: Codable {
    let ok: Bool
    let command: String
    let message: String
    let status: CliStatusSnapshot?
    let contacts: [CliContactRecord]?
    let clipboard: [CliClipboardRecord]?
    let apps: [CliAppRecord]?
}

private func printUsage() {
    let usage = """
    DroidLink CLI v3.1.0 (Local Unix IPC — zero network exposure)
    Usage:
      droidlink-cli [--json] status
      droidlink-cli [--json] contacts <query>
      droidlink-cli [--json] clipboard
      droidlink-cli [--json] apps [query]
      droidlink-cli [--json] call <number>
      droidlink-cli [--json] sms <number> <text>
      droidlink-cli [--json] send <file>
      droidlink-cli [--json] mirror [--app <package>]
      droidlink-cli [--json] action <lock_mac|ring_phone|scan_document|toggle_blackout|send_clipboard|toggle_hotspot|refresh_apps>
    """
    print(usage)
}

private func isValidPackageName(_ pkg: String) -> Bool {
    let t = pkg.trimmingCharacters(in: .whitespacesAndNewlines)
    guard t.count >= 3, t.count <= 160 else { return false }
    let parts = t.split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count >= 2 else { return false }
    for part in parts {
        guard let first = part.first,
              (first >= "a" && first <= "z") || (first >= "A" && first <= "Z") else { return false }
        for ch in part {
            let valid = (ch >= "a" && ch <= "z") || (ch >= "A" && ch <= "Z") || (ch >= "0" && ch <= "9") || ch == "_"
            if !valid { return false }
        }
    }
    return true
}

private func defaultBaseDir() -> URL {
    if let override = ProcessInfo.processInfo.environment["DROIDLINK_IPC_DIR"], !override.isEmpty {
        return URL(fileURLWithPath: override, isDirectory: true)
    }
    let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
    return appSupport.appendingPathComponent("DroidLink", isDirectory: true)
}

private func sendIpcRequest(_ request: CliIpcRequest, socketPath: String) -> Result<Data, Error> {
    #if canImport(Darwin)
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else {
        return .failure(NSError(domain: "droidlink-cli", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to create AF_UNIX socket"]))
    }
    defer { close(fd) }

    var timeout = timeval(tv_sec: 5, tv_usec: 0)
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
    let pathBytes = Array(socketPath.utf8)
    guard pathBytes.count < maxLen else {
        return .failure(NSError(domain: "droidlink-cli", code: 2, userInfo: [NSLocalizedDescriptionKey: "Socket path too long"]))
    }
    withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
        ptr.withMemoryRebound(to: CChar.self, capacity: maxLen) { cPtr in
            for idx in 0..<pathBytes.count { cPtr[idx] = CChar(bitPattern: pathBytes[idx]) }
            cPtr[pathBytes.count] = 0
        }
    }

    let connectRes = withUnsafePointer(to: &addr) { ptr in
        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
            Darwin.connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
    }
    guard connectRes == 0 else {
        return .failure(NSError(domain: "droidlink-cli", code: 3, userInfo: [NSLocalizedDescriptionKey: "DroidLink is not running (unable to connect to \(socketPath))."]))
    }

    guard var encoded = try? JSONEncoder().encode(request) else {
        return .failure(NSError(domain: "droidlink-cli", code: 4, userInfo: [NSLocalizedDescriptionKey: "Failed to encode IPC request"]))
    }
    encoded.append(0x0A)

    let wroteAll = encoded.withUnsafeBytes { raw -> Bool in
        guard let base = raw.baseAddress else { return false }
        var remaining = raw.count
        var offset = 0
        while remaining > 0 {
            let n = Darwin.write(fd, base.advanced(by: offset), remaining)
            if n <= 0 { return false }
            remaining -= n
            offset += n
        }
        return true
    }
    guard wroteAll else {
        return .failure(NSError(domain: "droidlink-cli", code: 5, userInfo: [NSLocalizedDescriptionKey: "Failed to send IPC request"]))
    }

    var response = Data()
    var buf = [UInt8](repeating: 0, count: 4096)
    while response.count < 262_144 {
        let n = Darwin.read(fd, &buf, buf.count)
        if n <= 0 { break }
        response.append(contentsOf: buf[0..<n])
        if let nl = response.firstIndex(of: 0x0A) {
            return .success(response.subdata(in: 0..<nl))
        }
    }
    return .success(response)
    #else
    return .failure(NSError(domain: "droidlink-cli", code: 99, userInfo: [NSLocalizedDescriptionKey: "Unsupported platform"]))
    #endif
}

private func printHumanReadable(_ resp: CliIpcResponse) {
    if !resp.ok {
        fputs("Error: \(resp.message)\n", stderr)
        return
    }
    if let st = resp.status {
        let state = st.connected ? "Connected" : "Disconnected"
        let peer = st.peerName ?? "None"
        print("DroidLink v\(st.version) — \(state)")
        print("Peer: \(peer) (\(st.transport))")
        if st.mirrorActive {
            print("Mirror: Active\(st.singleAppPackage.map { " (\($0))" } ?? "")")
        }
        return
    }
    if let contacts = resp.contacts {
        if contacts.isEmpty {
            print("No matching contacts.")
        } else {
            for c in contacts {
                print("\(c.name)\t\(c.phoneNumber)")
            }
        }
        return
    }
    if let clips = resp.clipboard {
        if clips.isEmpty {
            print("Clipboard history is empty.")
        } else {
            for (idx, item) in clips.enumerated() {
                print("\(idx + 1). \(item.preview)")
            }
        }
        return
    }
    if let apps = resp.apps {
        if apps.isEmpty {
            print("No installed Android apps cached yet.")
        } else {
            for app in apps {
                print("\(app.appName)\t\(app.packageName)")
            }
        }
        return
    }
    print(resp.message)
}

func runCliMain() -> Int32 {
    let rawArgs = Array(CommandLine.arguments.dropFirst())
    if rawArgs.isEmpty || rawArgs.contains("--help") || rawArgs.contains("-h") {
        printUsage()
        return rawArgs.isEmpty ? 2 : 0
    }

    var jsonOutput = false
    let positional = rawArgs.filter { arg in
        if arg == "--json" || arg == "-j" {
            jsonOutput = true
            return false
        }
        return true
    }

    guard let cmd = positional.first?.lowercased() else {
        printUsage()
        return 2
    }
    let rest = Array(positional.dropFirst())

    let baseDir = defaultBaseDir()
    let socketPath = baseDir.appendingPathComponent("ipc.sock").path
    let tokenPath = baseDir.appendingPathComponent("ipc.token").path

    guard let tokenRaw = try? String(contentsOfFile: tokenPath, encoding: .utf8) else {
        let msg = "DroidLink IPC token not found at \(tokenPath). Launch DroidLink.app first."
        if jsonOutput {
            printJsonError(command: cmd, message: msg)
        } else {
            fputs("Error: \(msg)\n", stderr)
        }
        return 1
    }
    let token = tokenRaw.trimmingCharacters(in: .whitespacesAndNewlines)

    var req = CliIpcRequest(token: token, command: cmd)
    switch cmd {
    case "status", "clipboard":
        if !rest.isEmpty {
            fputs("Unexpected arguments for '\(cmd)'.\n", stderr)
            return 2
        }
    case "contacts", "apps":
        req.query = rest.joined(separator: " ")
    case "call":
        guard rest.count == 1 else {
            fputs("Usage: droidlink-cli call <number>\n", stderr)
            return 2
        }
        req.number = rest[0]
    case "sms":
        guard rest.count >= 2 else {
            fputs("Usage: droidlink-cli sms <number> <text>\n", stderr)
            return 2
        }
        req.number = rest[0]
        req.text = rest.dropFirst().joined(separator: " ")
    case "send":
        guard rest.count == 1 else {
            fputs("Usage: droidlink-cli send <file>\n", stderr)
            return 2
        }
        req.filePath = rest[0]
    case "mirror":
        if rest.count == 2 && (rest[0] == "--app" || rest[0] == "-a") {
            guard isValidPackageName(rest[1]) else {
                fputs("Invalid Android package name '\(rest[1])'.\n", stderr)
                return 2
            }
            req.appPackage = rest[1]
        } else if rest.count == 1 && rest[0].hasPrefix("--app=") {
            let pkg = String(rest[0].dropFirst("--app=".count))
            guard isValidPackageName(pkg) else {
                fputs("Invalid Android package name '\(pkg)'.\n", stderr)
                return 2
            }
            req.appPackage = pkg
        } else if !rest.isEmpty {
            fputs("Usage: droidlink-cli mirror [--app <package>]\n", stderr)
            return 2
        }
    case "action":
        guard rest.count == 1 else {
            fputs("Usage: droidlink-cli action <name>\n", stderr)
            return 2
        }
        req.actionName = rest[0]
    default:
        fputs("Unknown command '\(cmd)'. Run with --help for usage.\n", stderr)
        return 2
    }

    switch sendIpcRequest(req, socketPath: socketPath) {
    case .failure(let err):
        if jsonOutput {
            printJsonError(command: cmd, message: err.localizedDescription)
        } else {
            fputs("Error: \(err.localizedDescription)\n", stderr)
        }
        return 1
    case .success(let data):
        if jsonOutput {
            if let text = String(data: data, encoding: .utf8) {
                print(text)
            }
            if let decoded = try? JSONDecoder().decode(CliIpcResponse.self, from: data), !decoded.ok {
                return 1
            }
            return 0
        }
        guard let decoded = try? JSONDecoder().decode(CliIpcResponse.self, from: data) else {
            fputs("Error: Unexpected response from DroidLink IPC.\n", stderr)
            return 1
        }
        printHumanReadable(decoded)
        return decoded.ok ? 0 : 1
    }
}

private func printJsonError(command: String, message: String) {
    let payload = CliIpcResponse(
        ok: false,
        command: command,
        message: message,
        status: nil,
        contacts: nil,
        clipboard: nil,
        apps: nil
    )
    if let data = try? JSONEncoder().encode(payload), let json = String(data: data, encoding: .utf8) {
        print(json)
    }
}

exit(runCliMain())
