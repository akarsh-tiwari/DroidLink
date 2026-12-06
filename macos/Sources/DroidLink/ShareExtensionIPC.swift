import AppKit
import Foundation

/// Shared local IPC mechanism between `DroidLinkShareExtension.appex` (Finder Share menu)
/// and the running `DroidLink.app` Menu Bar host, plus local `NSUserActivity` continuity support.
enum ShareExtensionIPC {

    static let notificationName = Notification.Name("com.droidlink.macos.ShareSpoolReady")
    static let statusFileName = "connected-devices.json"

    struct ConnectedDeviceSnapshot: Codable, Equatable, Identifiable {
        var id: String
        var name: String
        var transport: String
    }

    struct QueuedShareJob: Codable, Equatable {
        var jobId: String
        var targetDeviceId: String?
        var filePaths: [String]
        var sharedURL: String?
        var sharedText: String?
        var createdAt: Date
    }

    static var spoolDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let dir = base.appendingPathComponent("DroidLink/ShareSpool", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        return dir
    }

    static func publishConnectedDevices(_ devices: [ConnectedDeviceSnapshot]) {
        let file = spoolDirectory.appendingPathComponent(statusFileName)
        guard let data = try? JSONEncoder().encode(devices) else { return }
        try? data.write(to: file, options: .atomic)
    }

    static func readConnectedDevices() -> [ConnectedDeviceSnapshot] {
        let file = spoolDirectory.appendingPathComponent(statusFileName)
        guard let data = try? Data(contentsOf: file),
              let list = try? JSONDecoder().decode([ConnectedDeviceSnapshot].self, from: data) else {
            return []
        }
        return list
    }

    static func enqueueJob(_ job: QueuedShareJob) throws {
        let file = spoolDirectory.appendingPathComponent("job-\(job.jobId).json")
        let data = try JSONEncoder().encode(job)
        try data.write(to: file, options: .atomic)
        DistributedNotificationCenter.default().postNotificationName(
            notificationName,
            object: nil,
            userInfo: ["jobId": job.jobId],
            deliverImmediately: true
        )
    }

    static func drainQueuedJobs() -> [QueuedShareJob] {
        let dir = spoolDirectory
        guard let entries = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else {
            return []
        }
        var jobs: [QueuedShareJob] = []
        for url in entries where url.lastPathComponent.hasPrefix("job-") && url.pathExtension == "json" {
            if let data = try? Data(contentsOf: url),
               let job = try? JSONDecoder().decode(QueuedShareJob.self, from: data) {
                jobs.append(job)
            }
            try? FileManager.default.removeItem(at: url)
        }
        return jobs.sorted { $0.createdAt < $1.createdAt }
    }

    /// Publishes a local macOS `NSUserActivity` when a web link arrives from Android so Spotlight /
    /// Shortcuts / local Mac workflows can pick it up cleanly (never claiming Apple's private Handoff).
    @MainActor
    static func publishLocalWebActivity(url: URL, title: String?) -> NSUserActivity {
        let activity = NSUserActivity(activityType: "com.droidlink.macos.received-link")
        activity.title = title ?? url.host ?? "Shared Link from Android"
        activity.webpageURL = url
        activity.isEligibleForSearch = true
        activity.isEligibleForHandoff = false
        activity.becomeCurrent()
        return activity
    }
}
