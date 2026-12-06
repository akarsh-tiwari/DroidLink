import Foundation

extension AppState {

    func goWireless() {
        guard !isBusy else { return }
        Task { await goWirelessNow() }
    }

    private func goWirelessNow() async {
        guard let adb else { return show(.toolsMissing) }
        busyMessage = "Checking USB connection…"
        defer { busyMessage = nil }

        devices = await adb.devices()
        guard let usb = devices.first(where: { $0.connection == .usb && $0.isReady }) else {
            return show(FriendlyError(title: "Plug in your phone via USB once.",
                                      advice: "“Enable Wireless ADB over USB” requires a USB connection once, or use “Pair Wireless…” with QR code."))
        }

        busyMessage = "Reading phone Wi-Fi IP…"
        guard let ip = await adb.wifiIP(serial: usb.serial) else {
            return show(FriendlyError(title: "Couldn’t detect phone Wi-Fi address.",
                                      advice: "Ensure Wi-Fi is ON and connected to your local network."))
        }
        guard Validation.isPrivateLANIPv4(ip) else {
            return show(FriendlyError(title: "Non-private IP address refused.",
                                      advice: "Address \(ip) is not a private LAN IPv4 address."))
        }

        busyMessage = "Switching ADB to wireless mode…"
        let tcpip = await adb.run(["-s", usb.serial, "tcpip", String(wirelessPort)])
        guard tcpip.succeeded else {
            return show(FriendlyError(title: "Phone refused wireless ADB mode.",
                                      advice: "Unlock your phone and try again.",
                                      details: tcpip.combinedOutput))
        }
        try? await Task.sleep(for: .seconds(2))

        busyMessage = "Connecting to \(ip)…"
        var failure = await connectOverWiFi(adb, ip: ip, tries: 5)

        if let output = failure, FriendlyError.looksBlockedByMacOS(output) {
            busyMessage = "Restarting ADB server…"
            _ = await adb.run(["kill-server"])
            await adb.startServer()
            try? await Task.sleep(for: .seconds(2))
            failure = await connectOverWiFi(adb, ip: ip, tries: 3)
        }

        guard let failure else {
            savedIP = ip
            lastWasHotspot = false
            await refresh()
            quality = nil
            busyMessage = nil
            FriendlyError.info("Wireless Mirroring Ready!",
                               "Connected to your Android phone at \(ip). You can unplug USB anytime.")
            return
        }
        _ = await adb.run(["-s", usb.serial, "usb"])
        if FriendlyError.looksBlockedByMacOS(failure) {
            show(.localNetworkBlocked(details: failure))
        } else {
            show(FriendlyError(title: "Couldn’t connect over Wi-Fi.",
                               advice: "Ensure Mac and Android are on the same local Wi-Fi (client isolation OFF).",
                               details: failure))
        }
    }

    private func connectOverWiFi(_ adb: ADB, ip: String, tries: Int) async -> String? {
        var lastOutput = ""
        for _ in 1...tries {
            let attempt = await adb.connect(ip: ip, port: wirelessPort)
            if attempt.ok { return nil }
            lastOutput = attempt.output
            try? await Task.sleep(for: .seconds(1))
        }
        return lastOutput
    }

    func connectHotspot() {
        guard !isBusy else { return }
        Task { await connectHotspotNow() }
    }

    private func connectHotspotNow() async {
        guard let adb else { return show(.toolsMissing) }
        busyMessage = "Detecting Android hotspot…"
        defer { busyMessage = nil }

        guard let phoneIP = MacNetwork.wifiRouterIP() else {
            return show(FriendlyError(title: "Mac is not joined to a Wi-Fi hotspot.",
                                      advice: "Turn on Portable Hotspot on your phone, join it on this Mac, then click Connect via Hotspot."))
        }
        macRouterIP = phoneIP

        busyMessage = "Connecting to hotspot at \(phoneIP)…"
        var attempt = await adb.connect(ip: phoneIP, port: wirelessPort)

        let current = await adb.devices()
        let usb = current.first(where: { $0.connection == .usb && $0.isReady })
        if !attempt.ok, let usb {
            busyMessage = "Enabling wireless debugging…"
            _ = await adb.run(["-s", usb.serial, "tcpip", String(wirelessPort)])
            try? await Task.sleep(for: .seconds(2))
            for _ in 1...2 where !attempt.ok {
                attempt = await adb.connect(ip: phoneIP, port: wirelessPort)
                if !attempt.ok { try? await Task.sleep(for: .seconds(1)) }
            }
            if !attempt.ok {
                _ = await adb.run(["-s", usb.serial, "usb"])
            }
        }

        if attempt.ok {
            lastWasHotspot = true
            await refresh()
            quality = nil
            busyMessage = nil
            FriendlyError.info("Direct Hotspot Link Ready",
                               "DroidLink is connected directly to your phone’s Wi-Fi hotspot.")
            return
        }

        show(FriendlyError(title: "Couldn’t connect via Hotspot.",
                           advice: "Join your phone’s hotspot and ensure Wireless Debugging is ON (or plug in USB once).",
                           details: attempt.output))
    }

    func disconnectWireless() {
        guard !isBusy else { return }
        Task { await disconnectWirelessNow() }
    }

    private func disconnectWirelessNow() async {
        guard let adb else { return show(.toolsMissing) }
        busyMessage = "Disconnecting Wireless ADB…"
        defer { busyMessage = nil }

        if let serial = mirroredSerial, ADB.connectionType(for: serial) == .wifi {
            stopMirroring()
            for _ in 0..<170 where isMirroring { try? await Task.sleep(for: .milliseconds(100)) }
        }

        let current = await adb.devices()
        let paired = Set(await adb.mdnsServices().filter { $0.kind == .connect }.map { "\($0.ip):\($0.port)" })
        let plan = Self.wirelessOffPlan(current, pairedAddresses: paired, savedIP: savedIP, port: wirelessPort)
        var ok = false
        for step in plan.phone {
            if await adb.run(step.arguments).succeeded, step.counts { ok = true }
        }
        for command in plan.disconnect { _ = await adb.run(command) }
        await refresh()
        quality = nil

        if !ok {
            show(FriendlyError(title: "Disconnected on Mac.",
                               advice: "Your Mac closed Wireless ADB. Switch off Wireless debugging on your phone if desired."))
        }
    }

    struct WirelessOffStep: Equatable {
        let arguments: [String]
        let counts: Bool
    }

    nonisolated static func wirelessOffPlan(_ devices: [Device], pairedAddresses: Set<String>, savedIP: String?,
                                            port: Int) -> (phone: [WirelessOffStep], disconnect: [[String]]) {
        let ready = devices.filter(\.isReady)
        let wifi = ready.filter { $0.connection == .wifi }
        var phone: [WirelessOffStep] = []
        for device in wifi {
            let named = device.serial.contains("._adb-tls-connect._tcp")
            let classic = Validation.privateHostPort(device.serial)?.port == port
            if named || pairedAddresses.contains(device.serial) {
                phone.append(WirelessOffStep(arguments: ADB.wirelessDebuggingOff(serial: device.serial), counts: true))
            } else if classic {
                phone.append(WirelessOffStep(arguments: ["-s", device.serial, "usb"], counts: true))
            } else {
                phone.append(WirelessOffStep(arguments: ADB.wirelessDebuggingOff(serial: device.serial), counts: false))
                phone.append(WirelessOffStep(arguments: ["-s", device.serial, "usb"], counts: true))
            }
        }
        if wifi.isEmpty, let usb = ready.first(where: { $0.connection == .usb }) {
            phone.append(WirelessOffStep(arguments: ["-s", usb.serial, "usb"], counts: true))
        }

        var toDisconnect = devices.filter { $0.connection == .wifi }.map(\.serial)
        if let ip = savedIP { toDisconnect.append("\(ip):\(port)") }
        var seen = Set<String>()
        let disconnect = toDisconnect.filter { seen.insert($0).inserted }.map { ["disconnect", $0] }
        return (phone, disconnect)
    }
}
