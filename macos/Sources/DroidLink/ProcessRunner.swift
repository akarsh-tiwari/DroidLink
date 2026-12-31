import Foundation

/// The result of running a short command like `adb devices`.
struct ProcessResult {
    let exitCode: Int32
    let stdout: String
    let stderr: String
    let timedOut: Bool

    var succeeded: Bool { exitCode == 0 && !timedOut }
    /// stdout + stderr together, handy for "Show details".
    var combinedOutput: String {
        [stdout, stderr].filter { !$0.isEmpty }.joined(separator: "\n")
    }
}

/// A thread-safe byte buffer that keeps only the newest `limit` bytes.
/// Used to collect program output in memory (never written to disk).
final class OutputBuffer: @unchecked Sendable {
    private var data = Data()
    private let lock = NSLock()
    private let limit: Int

    init(limit: Int = 64 * 1024) { self.limit = limit }

    func append(_ chunk: Data) {
        lock.lock(); defer { lock.unlock() }
        data.append(chunk)
        if data.count > limit { data.removeFirst(data.count - limit) }
    }

    var text: String {
        lock.lock(); defer { lock.unlock() }
        return String(decoding: data, as: UTF8.self)
    }
}

/// Runs programs SAFELY:
///  - explicit executable URL + an arguments array (no shell, so no command injection),
///  - a small, controlled set of environment variables,
///  - a timeout so a stuck command can't hang the app.
enum ProcessRunner {

    /// Environment passed to adb/scrcpy. We copy only what they need.
    /// HOME matters: adb keeps its pairing key in ~/.android, so without it
    /// the phone would ask you to "Allow USB debugging" again.
    static func safeEnvironment(adbPath: String?) -> [String: String] {
        let current = ProcessInfo.processInfo.environment
        var env: [String: String] = [:]
        for key in ["HOME", "USER", "LOGNAME", "TMPDIR", "LANG"] {
            if let value = current[key] { env[key] = value }
        }
        // Fixed, trusted PATH (not the user's PATH).
        env["PATH"] = "/opt/homebrew/bin:/usr/bin:/bin"
        // Tell scrcpy exactly which adb to use.
        if let adbPath { env["ADB"] = adbPath }
        // The scrcpy inside the app needs to know where its own files are.
        env.merge(ToolLocator.builtInEnvironment) { _, builtIn in builtIn }
        return env
    }

    /// Async wrapper so the UI never freezes while a command runs.
    static func run(_ executable: URL, _ arguments: [String],
                    environment: [String: String], timeout: TimeInterval = 15,
                    outputLimit: Int = 64 * 1024, standardOutput: FileHandle? = nil) async -> ProcessResult {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let result = runBlocking(executable, arguments, environment: environment, timeout: timeout,
                                         outputLimit: outputLimit, standardOutput: standardOutput)
                continuation.resume(returning: result)
            }
        }
    }

    /// Runs a command and waits for it (used on a background thread, or at quit time).
    /// - outputLimit: how much output to keep (the newest bytes). Raise it for long lists.
    /// - onStart: called with the running process, so a long copy can be cancelled.
    /// - standardOutput: an open file to write the program's output into (a screenshot), instead
    ///   of keeping it in memory. `stdout` of the result is then empty.
    static func runBlocking(_ executable: URL, _ arguments: [String],
                            environment: [String: String], timeout: TimeInterval,
                            outputLimit: Int = 64 * 1024,
                            standardOutput: FileHandle? = nil,
                            onStart: ((Process) -> Void)? = nil) -> ProcessResult {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment
        process.standardInput = FileHandle.nullDevice

        let outPipe = Pipe(), errPipe = Pipe()
        process.standardOutput = standardOutput ?? outPipe
        process.standardError = errPipe

        // Read output on a dedicated serial queue via DispatchSource so pipe draining is strictly
        // serialized with process exit (eliminates the FileHandle.readabilityHandler race where
        // availableData reads bytes from the fd before terminationHandler fires, yet appends to
        // OutputBuffer after runBlocking has already returned an empty stdout).
        let ioQueue = DispatchQueue(label: "com.droidlink.processrunner.io")
        let cancelGroup = DispatchGroup()
        let outBuffer = OutputBuffer(limit: outputLimit), errBuffer = OutputBuffer()

        let outDrain: PipeDrainController? = standardOutput == nil
            ? PipeDrainController(
                fd: outPipe.fileHandleForReading.fileDescriptor,
                buffer: outBuffer,
                queue: ioQueue,
                cancelGroup: cancelGroup
            )
            : nil
        let errDrain = PipeDrainController(
            fd: errPipe.fileHandleForReading.fileDescriptor,
            buffer: errBuffer,
            queue: ioQueue,
            cancelGroup: cancelGroup
        )

        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }

        outDrain?.start()
        errDrain.start()

        do {
            try process.run()
        } catch {
            outDrain?.stopAndDrain(waitForEof: false)
            errDrain.stopAndDrain(waitForEof: false)
            cancelGroup.wait()
            return ProcessResult(exitCode: -1, stdout: "",
                                 stderr: "Could not start \(executable.lastPathComponent): \(error.localizedDescription)",
                                 timedOut: false)
        }
        onStart?(process)

        var timedOut = false
        if finished.wait(timeout: .now() + timeout) == .timedOut {
            timedOut = true
            process.terminate()                                  // polite SIGTERM
            if finished.wait(timeout: .now() + 2) == .timedOut { // still alive? force it
                kill(process.processIdentifier, SIGKILL)
                finished.wait()
            }
        }

        // Wait briefly for natural EOF on stdout/stderr (returns in microseconds for normal commands,
        // while staying bounded if a background helper like the adb server keeps the pipe open).
        outDrain?.stopAndDrain(waitForEof: !timedOut)
        errDrain.stopAndDrain(waitForEof: !timedOut)
        cancelGroup.wait()

        return ProcessResult(exitCode: process.terminationStatus,
                             stdout: outBuffer.text.trimmingCharacters(in: .whitespacesAndNewlines),
                             stderr: errBuffer.text.trimmingCharacters(in: .whitespacesAndNewlines),
                             timedOut: timedOut)
    }

    private final class PipeDrainController: @unchecked Sendable {
        private let fd: Int32
        private let buffer: OutputBuffer
        private let queue: DispatchQueue
        private let cancelGroup: DispatchGroup
        private let eofSemaphore = DispatchSemaphore(value: 0)
        private var source: DispatchSourceRead?
        private var didSignalEof = false
        private var isCancelled = false

        init(fd: Int32, buffer: OutputBuffer, queue: DispatchQueue, cancelGroup: DispatchGroup) {
            self.fd = fd
            self.buffer = buffer
            self.queue = queue
            self.cancelGroup = cancelGroup
        }

        func start() {
            let flags = fcntl(fd, F_GETFL)
            if flags >= 0 {
                _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
            }
            let readSource = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
            cancelGroup.enter()
            readSource.setEventHandler { [weak self] in
                self?.drainAvailableOnQueue()
            }
            readSource.setCancelHandler { [cancelGroup] in
                cancelGroup.leave()
            }
            self.source = readSource
            readSource.resume()
        }

        func stopAndDrain(waitForEof: Bool) {
            if waitForEof {
                _ = eofSemaphore.wait(timeout: .now() + 0.2)
            }
            queue.sync {
                drainAvailableOnQueue()
                cancelIfNeededOnQueue()
            }
        }

        private func drainAvailableOnQueue() {
            var bytes = [UInt8](repeating: 0, count: 4096)
            while true {
                let count = read(fd, &bytes, bytes.count)
                if count > 0 {
                    buffer.append(Data(bytes[0..<count]))
                } else if count == 0 {
                    signalEofOnQueue()
                    cancelIfNeededOnQueue()
                    break
                } else if errno == EINTR {
                    continue
                } else {
                    break
                }
            }
        }

        private func signalEofOnQueue() {
            guard !didSignalEof else { return }
            didSignalEof = true
            eofSemaphore.signal()
        }

        private func cancelIfNeededOnQueue() {
            guard !isCancelled else { return }
            isCancelled = true
            signalEofOnQueue()
            source?.cancel()
            source = nil
        }
    }
}
