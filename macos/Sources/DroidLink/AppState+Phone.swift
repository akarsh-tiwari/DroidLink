import AppKit

extension AppState {

    var currentPhone: Device? {
        if let serial = mirroredSerial {
            return devices.first { $0.serial == serial }
                ?? Device(serial: serial, state: "device", model: nil, connection: ADB.connectionType(for: serial))
        }
        return pickDevice(from: devices)
    }

    func takeScreenshot() {
        guard !isBusy else { return }
        Task { await takeScreenshotNow() }
    }

    private func takeScreenshotNow() async {
        guard let adb else { return show(.toolsMissing) }
        busyMessage = "Taking Android screenshot…"
        defer { busyMessage = nil }

        devices = await adb.devices()
        guard let phone = currentPhone else {
            if devices.contains(where: { $0.state == "unauthorized" }) { return show(.unauthorized()) }
            return show(.phoneNotFound())
        }
        guard let file = Self.newCaptureFile(in: .desktopDirectory, prefix: "DroidLink Screenshot", ending: "png") else {
            return show(FriendlyError(title: "Couldn’t access Desktop folder.", advice: "Nothing was saved."))
        }
        if let problem = await Self.saveScreenshot(adb: adb, serial: phone.serial, to: file) {
            return show(problem)
        }
        lastCapture = file
        NSSound(named: "Tink")?.play()
    }

    static func saveScreenshot(adb: ADB, serial: String, to file: URL) async -> FriendlyError? {
        let fd = open(file.path, O_WRONLY | O_CREAT | O_EXCL, 0o644)
        guard fd >= 0 else {
            let problem = errno
            let blocked = problem == EPERM || problem == EACCES
            return FriendlyError(
                title: "Couldn’t save screenshot.",
                advice: blocked
                    ? "Allow DroidLink in System Settings → Privacy & Security → Files and Folders, then try again."
                    : "Try again.",
                details: String(cString: strerror(problem)))
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        let failure = await adb.screenshot(serial: serial, into: handle)
        close(fd)

        let start = (try? FileHandle(forReadingFrom: file)).flatMap { reader -> Data? in
            defer { try? reader.close() }
            return try? reader.read(upToCount: 300)
        } ?? Data()
        if failure == nil, start.starts(with: ADB.pngSignature) { return nil }

        try? FileManager.default.removeItem(at: file)
        let phoneSaid = String(decoding: start, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return FriendlyError(
            title: "Couldn’t capture screenshot.",
            advice: "Unlock the phone and try again (secure banking/DRM screens prohibit capture).",
            details: failure ?? (phoneSaid.isEmpty ? "Empty image received." : phoneSaid))
    }

    func showLastCapture() {
        guard let lastCapture else { return }
        guard FileManager.default.fileExists(atPath: lastCapture.path) else {
            self.lastCapture = nil
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([lastCapture])
    }

    func readBatteryIfNeeded() async {
        // If Continuity TLS already streamed live battery, only fallback to ADB when Continuity is offline!
        if continuityConnected, battery != nil { return }
        guard let adb, let phone = currentPhone else {
            if !continuityConnected { battery = nil }
            return
        }
        if let batteryReadAt, Date().timeIntervalSince(batteryReadAt) < 10 { return }
        batteryReadAt = Date()
        if let read = await adb.battery(serial: phone.serial) {
            battery = read
            if lowBatteryAlertsEnabled {
                notificationManager.checkLowBatteryWarning(read, deviceName: phone.displayName)
            }
        }
    }

    private func appListKey(_ phone: Device) -> String { phone.model ?? phone.serial }

    var appsForCurrentPhone: [PhoneApp]? {
        guard let phone = currentPhone, let list = phoneApps, list.phone == appListKey(phone) else { return nil }
        return list.apps
    }

    func loadApps() {
        guard !isLoadingApps else { return }
        Task { await loadAppsNow() }
    }

    private func loadAppsNow() async {
        guard let adb, let scrcpyURL else { return show(.toolsMissing) }
        devices = await adb.devices()
        guard let phone = currentPhone else { return show(.phoneNotFound()) }
        isLoadingApps = true
        defer { isLoadingApps = false }

        let result = await ProcessRunner.run(scrcpyURL, ["-s", phone.serial, "--list-apps"],
                                             environment: adb.environment, timeout: 90, outputLimit: 512 * 1024)
        let apps = ScrcpyOutput.apps(in: result.combinedOutput)
        guard !apps.isEmpty else {
            return show(FriendlyError(title: "Couldn’t read Android app list.",
                                      advice: "Unlock your phone and try again.",
                                      details: result.combinedOutput))
        }
        phoneApps = (appListKey(phone), apps)
    }

    func openApp(_ app: PhoneApp) {
        guard Validation.isSafePackageName(app.package) else { return }
        guard isMirroring, let serial = mirroredSerial, let adb else {
            return mirror(startApp: app.package)
        }
        Task {
            if await adb.openApp(app.package, serial: serial) != nil {
                restartMirror(startApp: app.package)
            }
        }
    }
}
