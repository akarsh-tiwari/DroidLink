import Foundation

struct PhoneItem {
    let name: String
    let path: String
    let isFolder: Bool
    let size: Int64
}

/// Safe non-destructive ADB file transfers with collision-free naming, cancellation, and batch retry.
final class FileTransfers: @unchecked Sendable {

    struct Summary: Equatable {
        var copied = 0
        var failures: [String] = []
        var cancelled = false
        var changedPhone = false
    }

    struct Failure: LocalizedError {
        let reason: String
        var errorDescription: String? { reason }
    }

    private enum LastBatch {
        case send(urls: [URL], folder: PhoneFolder, adb: ADB, serial: String)
        case save(items: [PhoneItem], directory: URL, adb: ADB, serial: String, whenDone: ([URL]) -> Void)
    }

    let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "com.droidlink.adb.transfers"
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInitiated
        return queue
    }()

    var onActivity: ((String) -> Void)?
    var onFinished: ((Summary) -> Void)?

    private let lock = NSLock()
    private var running: Process?
    private var cancelRequested = false
    private var summary = Summary()
    private var finished: Summary?
    private var lastBatch: LastBatch?

    var isBusy: Bool { queue.operationCount > 0 }

    var lastSummary: Summary? {
        lock.lock(); defer { lock.unlock() }
        return finished
    }

    var canRetry: Bool {
        lock.lock(); defer { lock.unlock() }
        guard let finished, lastBatch != nil else { return false }
        return !finished.failures.isEmpty || finished.cancelled
    }

    func retryLastBatch() {
        lock.lock()
        let batch = lastBatch
        lock.unlock()
        guard let batch, !isBusy else { return }
        switch batch {
        case .send(let urls, let folder, let adb, let serial):
            send(urls, into: folder, using: adb, serial: serial)
        case .save(let items, let directory, let adb, let serial, let whenDone):
            save(items, into: directory, using: adb, serial: serial, whenDone: whenDone)
        }
    }

    // MARK: Mac → phone

    func send(_ urls: [URL], into folder: PhoneFolder, using adb: ADB, serial: String) {
        lock.lock()
        lastBatch = .send(urls: urls, folder: folder, adb: adb, serial: serial)
        lock.unlock()

        queue.addOperation { [self] in
            defer { jobEnded() }
            begin(changesPhone: true)

            announce("Checking destination folder on Android…")
            guard case .files(let existing, _) = adb.listBlocking(folder, serial: serial) else {
                record(folder.title, failure: "couldn't read destination folder on the phone")
                return
            }
            var taken = Set(existing.map { $0.name.lowercased() })

            for (index, url) in urls.enumerated() {
                if isCancelled { break }
                let original = url.lastPathComponent
                guard Validation.isSafeFileName(original) else {
                    record(original, failure: "its name contains unsupported characters")
                    continue
                }
                guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey]) else {
                    record(original, failure: "it can't be read on this Mac")
                    continue
                }
                let name = Self.freeName(for: original, taken: &taken)
                announce("Sending to Android: \(original)" + Self.counter(index, of: urls.count))

                let bytes = values.isDirectory == true ? nil : values.fileSize.map(Int64.init)
                let result = adb.pushBlocking(url, to: folder.path(of: name), serial: serial,
                                              timeout: Self.timeout(forBytes: bytes), onStart: track)
                record(name, failure: result.succeeded ? nil : failureText(for: result))
            }
        }
    }

    // MARK: Phone → Mac

    func save(_ items: [PhoneItem], into directory: URL, using adb: ADB, serial: String,
              whenDone: @escaping ([URL]) -> Void) {
        lock.lock()
        lastBatch = .save(items: items, directory: directory, adb: adb, serial: serial, whenDone: whenDone)
        lock.unlock()

        queue.addOperation { [self] in
            begin(changesPhone: false)
            let existing = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
            var taken = Set(existing.map { $0.lowercased() })
            var saved: [URL] = []

            for (index, item) in items.enumerated() {
                if isCancelled { break }
                let destination = directory.appendingPathComponent(Self.freeName(for: item.name, taken: &taken))
                announce("Receiving to Mac: \(item.name)" + Self.counter(index, of: items.count))
                let failure = pull(item, to: destination, using: adb, serial: serial)
                record(item.name, failure: failure)
                if failure == nil { saved.append(destination) }
            }

            let result = saved
            jobEnded()
            DispatchQueue.main.async { whenDone(result) }
        }
    }

    func writePromised(_ item: PhoneItem, to destination: URL, using adb: ADB, serial: String) -> Error? {
        defer { jobEnded() }
        begin(changesPhone: false)
        announce("Copying to Finder: \(item.name)")
        let failure = pull(item, to: destination, using: adb, serial: serial)
        record(item.name, failure: failure)
        guard let failure else { return nil }
        return failure == Self.stopped ? CocoaError(.userCancelled) : Failure(reason: "\(item.name): \(failure)")
    }

    private func pull(_ item: PhoneItem, to destination: URL, using adb: ADB, serial: String) -> String? {
        if isCancelled { return Self.stopped }
        guard !FileManager.default.fileExists(atPath: destination.path) || Self.isEmptyFile(destination) else {
            return "a file with that name already exists (refused to overwrite)"
        }
        let result = adb.pullBlocking(item.path, to: destination, serial: serial,
                                      timeout: Self.timeout(forBytes: item.isFolder ? nil : item.size),
                                      onStart: track)
        if result.succeeded { return nil }
        try? FileManager.default.removeItem(at: destination)
        return failureText(for: result)
    }

    func cancel() {
        guard isBusy else { return }
        lock.lock()
        cancelRequested = true
        let process = running
        lock.unlock()
        if let process, process.isRunning { process.terminate() }
    }

    private var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelRequested
    }

    private func track(_ process: Process) {
        lock.lock()
        running = process
        let stopNow = cancelRequested
        lock.unlock()
        if stopNow { process.terminate() }
    }

    private static let stopped = "stopped"

    private func begin(changesPhone: Bool) {
        lock.lock()
        finished = nil
        if changesPhone { summary.changedPhone = true }
        lock.unlock()
    }

    private func failureText(for result: ProcessResult) -> String {
        isCancelled ? Self.stopped : Self.reason(from: result)
    }

    private func record(_ name: String, failure: String?) {
        lock.lock(); defer { lock.unlock() }
        running = nil
        if let failure {
            if failure != Self.stopped { summary.failures.append("\(name): \(failure)") }
        } else {
            summary.copied += 1
        }
    }

    private func announce(_ text: String) {
        let waiting = queue.operationCount - 1
        let line = waiting > 0 ? "\(text) · \(waiting) more waiting" : text
        DispatchQueue.main.async { self.onActivity?(line) }
    }

    private func jobEnded() {
        lock.lock()
        running = nil
        let isLast = queue.operationCount <= 1
        var result = summary
        if isLast {
            result.cancelled = cancelRequested
            summary = Summary()
            cancelRequested = false
            finished = result
        }
        lock.unlock()
        if isLast { DispatchQueue.main.async { self.onFinished?(result) } }
    }

    private static func counter(_ index: Int, of total: Int) -> String {
        total > 1 ? " (\(index + 1) of \(total))" : ""
    }

    static func freeName(for name: String, taken: inout Set<String>) -> String {
        var base = name, ending = ""
        if let dot = name.lastIndex(of: "."), dot != name.startIndex {
            base = String(name[..<dot])
            ending = String(name[dot...])
        }
        var candidate = name
        var number = 2
        while taken.contains(candidate.lowercased()) {
            candidate = "\(base) (\(number))\(ending)"
            number += 1
        }
        taken.insert(candidate.lowercased())
        return candidate
    }

    private static func isEmptyFile(_ url: URL) -> Bool {
        let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        return values?.isRegularFile == true && values?.fileSize == 0
    }

    static func timeout(forBytes bytes: Int64?) -> TimeInterval {
        guard let bytes else { return 2 * 3600 }
        return min(4 * 3600, 120 + Double(bytes) / 100_000)
    }

    static func reason(from result: ProcessResult) -> String {
        if result.timedOut { return "it took too long and was stopped" }
        let text = result.combinedOutput.lowercased()
        let blocked = text.contains("permission denied") || text.contains("not permitted")

        if text.contains("no space left") { return "there isn't enough free space" }
        if blocked && text.contains("remote") { return "the phone doesn't allow using that folder" }
        if text.contains("operation not permitted") {
            return "macOS blocked that folder (allow DroidLink in System Settings → Privacy & Security → Files and Folders)"
        }
        if blocked { return "that folder can't be used" }
        if text.contains("device offline") || text.contains("no devices") || text.contains("connection reset")
            || (text.contains("device") && text.contains("not found")) || text.hasSuffix("closed") {
            return "the phone was disconnected"
        }
        if text.contains("does not exist") || text.contains("no such file") { return "it is no longer there" }

        let lastLine = result.combinedOutput.split(separator: "\n").last.map(String.init) ?? "adb gave no reason"
        return lastLine.replacingOccurrences(of: "adb: error: ", with: "")
    }
}
