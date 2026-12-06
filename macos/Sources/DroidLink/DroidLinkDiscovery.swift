import Foundation
import Network

/// Discovered DroidLink peer over Bonjour (`_droidlink._tcp`).
struct DiscoveredDroidLinkPeer: Equatable, Identifiable {
    var deviceId: String
    var name: String
    var platform: String
    var model: String
    var hostIP: String?
    var controlPort: Int
    var transferPort: Int
    var shortFingerprint: String
    var endpoint: NWEndpoint

    var id: String { deviceId }
}

/// Discovers Android DroidLink instances on the local network using Apple's `Network.framework` (`NWBrowser`).
final class DroidLinkDiscovery: @unchecked Sendable {

    var onPeersChanged: (([DiscoveredDroidLinkPeer]) -> Void)?

    private let queue = DispatchQueue(label: "com.droidlink.discovery", qos: .userInitiated)
    private var browser: NWBrowser?
    private let localDeviceId: String

    init(localDeviceId: String) {
        self.localDeviceId = localDeviceId
    }

    func start() {
        queue.async { [self] in
            guard browser == nil else { return }
            let params = NWParameters()
            params.includePeerToPeer = true
            let descriptor = NWBrowser.Descriptor.bonjourWithTXTRecord(
                type: DroidLinkProtocol.bonjourServiceType,
                domain: nil
            )
            let browser = NWBrowser(for: descriptor, using: params)
            browser.browseResultsChangedHandler = { [weak self] results, _ in
                self?.handleResults(results)
            }
            browser.stateUpdateHandler = { [weak self] state in
                if case .failed = state {
                    self?.restartLater()
                }
            }
            self.browser = browser
            browser.start(queue: queue)
        }
    }

    func stop() {
        queue.async { [self] in
            browser?.cancel()
            browser = nil
        }
    }

    private func restartLater() {
        browser?.cancel()
        browser = nil
        queue.asyncAfter(deadline: .now() + 3) { [weak self] in
            self?.start()
        }
    }

    private func handleResults(_ results: Set<NWBrowser.Result>) {
        var peers: [DiscoveredDroidLinkPeer] = []
        for result in results {
            guard case .bonjour(let txt) = result.metadata else { continue }
            let dict = Self.parseTXT(txt)
            guard let id = dict["id"], Validation.isSafeIdentifier(id), id != localDeviceId else { continue }
            let plat = dict["plat"] ?? "android"
            guard plat == "android" else { continue }
            let name = QuickShareInbound.cleanLabel(dict["name"] ?? "Android Phone", fallback: "Android Phone")
            let model = QuickShareInbound.cleanLabel(dict["model"] ?? "Android", fallback: "Android")
            let wsPort = dict["ws"].flatMap(Int.init) ?? Int(DroidLinkProtocol.defaultControlPort)
            let xferPort = dict["xfer"].flatMap(Int.init) ?? Int(DroidLinkProtocol.defaultTransferPort)
            guard Validation.isValidPort(wsPort), Validation.isValidPort(xferPort) else { continue }
            let fp = dict["fp"] ?? ""
            let ip = dict["ip"].flatMap { Validation.isPrivateLANIPv4($0) ? $0 : nil }

            peers.append(DiscoveredDroidLinkPeer(
                deviceId: id,
                name: name,
                platform: plat,
                model: model,
                hostIP: ip,
                controlPort: wsPort,
                transferPort: xferPort,
                shortFingerprint: fp,
                endpoint: result.endpoint
            ))
        }
        let sorted = peers.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        DispatchQueue.main.async { [weak self] in
            self?.onPeersChanged?(sorted)
        }
    }

    static func parseTXT(_ record: NWTXTRecord) -> [String: String] {
        var out: [String: String] = [:]
        for key in ["v", "id", "name", "plat", "model", "ip", "ws", "xfer", "fp"] {
            if let entry = record.getEntry(for: key) {
                switch entry {
                case .string(let s): out[key] = s
                case .data(let d):
                    if let s = String(data: d, encoding: .utf8) { out[key] = s }
                default: break
                }
            }
        }
        return out
    }
}
