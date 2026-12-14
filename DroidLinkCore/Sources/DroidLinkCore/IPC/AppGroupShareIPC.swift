// Built with DroidLink by Vaibhav Tripathi.

import Foundation

/// A queued share item staged by `DroidLinkiOSShareExtension` into the App Group container
/// and drained automatically by `DroidLinkiOS`.
public struct SharedExtensionTransferJob: Codable, Identifiable, Equatable, Sendable {
    public enum PayloadKind: String, Codable, Sendable {
        case file
        case url
        case text
    }

    public let id: String
    public let kind: PayloadKind
    public let targetMacDeviceId: String?
    public let stagedFileName: String?
    public let mimeType: String?
    public let textOrURL: String?
    public let createdAtMs: Int64

    public init(
        id: String = UUID().uuidString,
        kind: PayloadKind,
        targetMacDeviceId: String? = nil,
        stagedFileName: String? = nil,
        mimeType: String? = nil,
        textOrURL: String? = nil,
        createdAtMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) {
        self.id = id
        self.kind = kind
        self.targetMacDeviceId = targetMacDeviceId
        self.stagedFileName = stagedFileName
        self.mimeType = mimeType
        self.textOrURL = textOrURL
        self.createdAtMs = createdAtMs
    }
}

/// App Group file-spool IPC connecting `DroidLinkiOSShareExtension` ("Send via DroidLink") with `DroidLinkiOS`.
public final class AppGroupShareIPC: @unchecked Sendable {
    private let baseDirectory: URL
    private let lock = NSLock()

    public init(
        appGroupIdentifier: String = DroidLinkAppMetadata.iosAppGroupIdentifier,
        customDirectory: URL? = nil
    ) {
        if let customDirectory {
            self.baseDirectory = customDirectory
        } else if let groupURL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupIdentifier) {
            self.baseDirectory = groupURL.appendingPathComponent("ShareSpool", isDirectory: true)
        } else {
            let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.baseDirectory = caches.appendingPathComponent("DroidLinkShareSpool", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: jobsDirectory, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: stagedFilesDirectory, withIntermediateDirectories: true)
    }

    public var jobsDirectory: URL { baseDirectory.appendingPathComponent("jobs", isDirectory: true) }
    public var stagedFilesDirectory: URL { baseDirectory.appendingPathComponent("files", isDirectory: true) }

    /// Copies a shared file into the App Group spool and writes an atomic job descriptor.
    @discardableResult
    public func enqueueFile(
        sourceURL: URL,
        suggestedName: String? = nil,
        mimeType: String = "application/octet-stream",
        targetMacDeviceId: String? = nil
    ) throws -> SharedExtensionTransferJob {
        lock.lock()
        defer { lock.unlock() }
        try FileManager.default.createDirectory(at: jobsDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: stagedFilesDirectory, withIntermediateDirectories: true)

        let jobId = UUID().uuidString
        let cleanName = DroidLinkValidation.sanitizeFileName(suggestedName ?? sourceURL.lastPathComponent)
        let stagedName = "\(jobId)_\(cleanName)"
        let destination = stagedFilesDirectory.appendingPathComponent(stagedName)
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.copyItem(at: sourceURL, to: destination)

        let job = SharedExtensionTransferJob(
            id: jobId,
            kind: .file,
            targetMacDeviceId: targetMacDeviceId,
            stagedFileName: stagedName,
            mimeType: mimeType
        )
        try writeJobLocked(job)
        return job
    }

    @discardableResult
    public func enqueueURL(_ urlString: String, targetMacDeviceId: String? = nil) throws -> SharedExtensionTransferJob {
        lock.lock()
        defer { lock.unlock() }
        try FileManager.default.createDirectory(at: jobsDirectory, withIntermediateDirectories: true)
        let job = SharedExtensionTransferJob(
            kind: .url,
            targetMacDeviceId: targetMacDeviceId,
            textOrURL: urlString
        )
        try writeJobLocked(job)
        return job
    }

    @discardableResult
    public func enqueueText(_ text: String, targetMacDeviceId: String? = nil) throws -> SharedExtensionTransferJob {
        lock.lock()
        defer { lock.unlock() }
        try FileManager.default.createDirectory(at: jobsDirectory, withIntermediateDirectories: true)
        let job = SharedExtensionTransferJob(
            kind: .text,
            targetMacDeviceId: targetMacDeviceId,
            textOrURL: text
        )
        try writeJobLocked(job)
        return job
    }

    public func pendingJobs() -> [SharedExtensionTransferJob] {
        lock.lock()
        defer { lock.unlock() }
        guard let entries = try? FileManager.default.contentsOfDirectory(at: jobsDirectory, includingPropertiesForKeys: nil) else {
            return []
        }
        return entries
            .filter { $0.pathExtension == "json" }
            .compactMap { url -> SharedExtensionTransferJob? in
                guard let data = try? Data(contentsOf: url) else { return nil }
                return try? JSONDecoder().decode(SharedExtensionTransferJob.self, from: data)
            }
            .sorted { $0.createdAtMs < $1.createdAtMs }
    }

    public func stagedFileURL(for job: SharedExtensionTransferJob) -> URL? {
        guard let name = job.stagedFileName else { return nil }
        let url = stagedFilesDirectory.appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    public func completeJob(_ job: SharedExtensionTransferJob, removeStagedFile: Bool = true) {
        lock.lock()
        defer { lock.unlock() }
        let jobURL = jobsDirectory.appendingPathComponent("\(job.id).json")
        try? FileManager.default.removeItem(at: jobURL)
        if removeStagedFile, let name = job.stagedFileName {
            try? FileManager.default.removeItem(at: stagedFilesDirectory.appendingPathComponent(name))
        }
    }

    private func writeJobLocked(_ job: SharedExtensionTransferJob) throws {
        let data = try JSONEncoder().encode(job)
        let jobURL = jobsDirectory.appendingPathComponent("\(job.id).json")
        try data.write(to: jobURL, options: .atomic)
    }
}
