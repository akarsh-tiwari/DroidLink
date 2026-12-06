import Foundation

extension AppState {

    func checkQualityIfNeeded() {
        guard let target = pickDevice(from: devices) else {
            quality = nil
            return
        }
        guard !isCheckingQuality else { return }
        if let quality, quality.link == linkKind(for: target),
           Date().timeIntervalSince(quality.measuredAt) < 20 {
            return
        }
        isCheckingQuality = true
        let check = Task { await measureQuality(for: target, pingCount: 12) }
        qualityCheck = (linkKind(for: target), check)
        Task {
            quality = await check.value
            isCheckingQuality = false
            qualityCheck = nil
        }
    }

    func recentQuality(for target: Device) async -> ConnectionQuality? {
        if let quality, quality.link == linkKind(for: target),
           Date().timeIntervalSince(quality.measuredAt) < 60 {
            return quality
        }
        if let running = qualityCheck, running.link == linkKind(for: target) {
            return await running.task.value
        }
        let fresh = await measureQuality(for: target, pingCount: 8)
        quality = fresh
        return fresh
    }

    private func linkKind(for target: Device) -> ConnectionQuality.Link {
        if target.connection == .usb { return .usb }
        return isHotspot(target) ? .hotspot : .router
    }

    private func measureQuality(for target: Device, pingCount: Int) async -> ConnectionQuality {
        let link = linkKind(for: target)
        guard link != .usb else { return ConnectionQuality(link: .usb) }

        let macBand = MacNetwork.wifiLink()?.band
        var phoneBand: WiFiBand?
        if link == .router, let adb {
            phoneBand = await adb.wifiBand(serial: target.serial)
        }
        guard let ip = ADB.ipAddress(ofSerial: target.serial) else {
            return ConnectionQuality(link: link, phoneBand: phoneBand, macBand: macBand, canPing: false)
        }
        let ping = await Pinger.ping(ip, count: pingCount)
        return ConnectionQuality(link: link, phoneBand: phoneBand, macBand: macBand, ping: ping)
    }
}
