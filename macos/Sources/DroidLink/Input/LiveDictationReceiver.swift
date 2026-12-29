// Built with DroidLink by Vaibhav Tripathi.

#if canImport(ApplicationServices)
import ApplicationServices
#endif
#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Combine
import DroidLinkCore
import Foundation

/// Minimal keyboard mutation computed by `DictationChunkDiffEngine` for a dictation chunk.
public struct DictationInjectionAction: Equatable, Sendable {
    public let backspaceCount: Int
    public let textToInsert: String

    public init(backspaceCount: Int = 0, textToInsert: String = "") {
        self.backspaceCount = max(0, backspaceCount)
        self.textToInsert = textToInsert
    }

    public var isNoOp: Bool {
        backspaceCount == 0 && textToInsert.isEmpty
    }

    public static let none = DictationInjectionAction()
}

/// Deterministic interim-to-final diffing & sanitization engine for Voice-to-Mac Live Dictation (`[FEAT-20]`).
///
/// Guarantees:
/// - Strips unsafe ASCII control characters (preserving spaces, tabs, and newlines).
/// - Computes longest-common-prefix delta between the previous interim utterance and updated chunk,
///   emitting only the minimal backspace count + newly added suffix so words are never duplicated.
/// - Drops duplicate / out-of-order `seq` packets cleanly.
/// - Resets interim buffer after each `isFinal` utterance so consecutive sentences flow naturally.
public struct DictationChunkDiffEngine: Sendable {
    public static let maxChunkCharacters: Int = 4096

    public private(set) var activeSessionId: String?
    public private(set) var currentInterimText: String = ""
    public private(set) var lastProcessedSeq: Int = -1
    public private(set) var hasCommittedAnyUtterance: Bool = false

    public init() {}

    /// Strips unsafe control bytes, normalizes CRLF, and caps chunk size cleanly.
    public static func sanitize(_ raw: String) -> String {
        guard !raw.isEmpty else { return "" }
        let normalizedLineEndings = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        var scalars = String.UnicodeScalarView()
        scalars.reserveCapacity(min(normalizedLineEndings.unicodeScalars.count, maxChunkCharacters))

        for scalar in normalizedLineEndings.unicodeScalars {
            let v = scalar.value
            if v == 0x09 || v == 0x0A || (v >= 0x20 && v != 0x7F) {
                scalars.append(scalar)
                if scalars.count >= maxChunkCharacters {
                    break
                }
            }
        }
        return String(scalars)
    }

    public mutating func startSession(_ sessionId: String) {
        activeSessionId = sessionId
        currentInterimText = ""
        lastProcessedSeq = -1
        hasCommittedAnyUtterance = false
    }

    public mutating func reset() {
        activeSessionId = nil
        currentInterimText = ""
        lastProcessedSeq = -1
        hasCommittedAnyUtterance = false
    }

    /// Processes an incoming `voice_dictation_chunk` and returns the exact minimal edit action.
    public mutating func processChunk(
        sessionId: String,
        seq: Int,
        text: String,
        isFinal: Bool
    ) -> DictationInjectionAction {
        if activeSessionId != sessionId {
            startSession(sessionId)
        }
        if seq <= lastProcessedSeq {
            return .none
        }
        lastProcessedSeq = seq

        let sanitized = Self.sanitize(text)
        guard !sanitized.isEmpty else {
            if isFinal {
                currentInterimText = ""
            }
            return .none
        }

        // Prefix a separating space if a new utterance follows a prior finalized utterance.
        let targetText: String
        if currentInterimText.isEmpty && hasCommittedAnyUtterance && !sanitized.hasPrefix(" ") && !sanitized.hasPrefix("\n") {
            targetText = " " + sanitized
        } else {
            targetText = sanitized
        }

        let action = Self.diff(previous: currentInterimText, next: targetText)
        if isFinal {
            currentInterimText = ""
            hasCommittedAnyUtterance = true
        } else {
            currentInterimText = targetText
        }
        return action
    }

    /// Reconciles optional `finalText` on `voice_dictation_stop` without duplicating already-inserted words.
    public mutating func finalizeSession(sessionId: String, finalText: String?) -> DictationInjectionAction {
        guard activeSessionId == nil || activeSessionId == sessionId else {
            return .none
        }
        defer { reset() }

        guard let finalText else {
            return .none
        }
        let sanitized = Self.sanitize(finalText)
        guard !sanitized.isEmpty else {
            return .none
        }

        // If interim buffer is empty and we already committed final chunks, skip duplicating the whole transcript.
        if currentInterimText.isEmpty && hasCommittedAnyUtterance {
            return .none
        }
        return Self.diff(previous: currentInterimText, next: sanitized)
    }

    /// Computes minimal `(backspaceCount, textToInsert)` transforming `previous` into `next`.
    public static func diff(previous: String, next: String) -> DictationInjectionAction {
        if previous == next {
            return .none
        }
        let prevChars = Array(previous)
        let nextChars = Array(next)
        var common = 0
        let limit = min(prevChars.count, nextChars.count)
        while common < limit && prevChars[common] == nextChars[common] {
            common += 1
        }
        let backspaces = prevChars.count - common
        let insertion = String(nextChars[common...])
        return DictationInjectionAction(backspaceCount: backspaces, textToInsert: insertion)
    }
}

/// Rate limiter guarding `CGEvent` keyboard injection against flooding.
public struct DictationInjectionRateLimiter: Sendable {
    public let minIntervalSeconds: Double
    public let maxCharactersPerSecond: Int

    private var lastEventSeconds: Double = -.infinity
    private var windowStartSeconds: Double = 0
    private var charsInWindow: Int = 0

    public init(minIntervalSeconds: Double = 0.012, maxCharactersPerSecond: Int = 400) {
        self.minIntervalSeconds = max(0, minIntervalSeconds)
        self.maxCharactersPerSecond = max(20, maxCharactersPerSecond)
    }

    /// Returns whether an injection of `characterCount` characters is permitted at `nowSeconds`.
    public mutating func shouldAllow(characterCount: Int, nowSeconds: Double) -> Bool {
        if nowSeconds - windowStartSeconds >= 1.0 {
            windowStartSeconds = nowSeconds
            charsInWindow = 0
        }
        guard (nowSeconds - lastEventSeconds) >= minIntervalSeconds else {
            return false
        }
        guard (charsInWindow + max(1, characterCount)) <= maxCharactersPerSecond else {
            return false
        }
        lastEventSeconds = nowSeconds
        charsInWindow += max(1, characterCount)
        return true
    }

    public mutating func reset() {
        lastEventSeconds = -.infinity
        windowStartSeconds = 0
        charsInWindow = 0
    }
}

/// Abstraction for injecting Unicode dictation into the focused macOS field (mockable in tests).
public protocol DictationKeyEventInjector: Sendable {
    func isAccessibilityGranted() -> Bool
    func sendBackspaces(count: Int)
    func insertUnicodeText(_ text: String)
}

/// Production macOS `CGEvent` (`keyboardSetUnicodeString`) injector with Accessibility guard.
public struct SystemCGEventDictationInjector: DictationKeyEventInjector {
    public static let maxUtf16SliceLength = 20

    public init() {}

    public func isAccessibilityGranted() -> Bool {
        #if os(macOS) && canImport(ApplicationServices)
        return AXIsProcessTrusted()
        #else
        return false
        #endif
    }

    public func sendBackspaces(count: Int) {
        #if os(macOS) && canImport(CoreGraphics)
        guard count > 0, isAccessibilityGranted() else { return }
        let clampedCount = min(count, 512)
        let deleteKeyCode: CGKeyCode = 0x33 // macOS kVK_Delete (Backspace)
        for _ in 0..<clampedCount {
            if let down = CGEvent(keyboardEventSource: nil, virtualKey: deleteKeyCode, keyDown: true),
               let up = CGEvent(keyboardEventSource: nil, virtualKey: deleteKeyCode, keyDown: false) {
                down.post(tap: .cghidEventTap)
                up.post(tap: .cghidEventTap)
            }
        }
        #endif
    }

    public func insertUnicodeText(_ text: String) {
        #if os(macOS) && canImport(CoreGraphics)
        guard !text.isEmpty, isAccessibilityGranted() else { return }
        let utf16Units = Array(text.utf16)
        var offset = 0
        while offset < utf16Units.count {
            let end = min(offset + Self.maxUtf16SliceLength, utf16Units.count)
            var slice = Array(utf16Units[offset..<end])
            if let down = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true),
               let up = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: false) {
                slice.withUnsafeMutableBufferPointer { buf in
                    guard let base = buf.baseAddress else { return }
                    down.keyboardSetUnicodeString(stringLength: buf.count, unicodeString: base)
                    up.keyboardSetUnicodeString(stringLength: buf.count, unicodeString: base)
                }
                down.post(tap: .cghidEventTap)
                up.post(tap: .cghidEventTap)
            }
            offset = end
        }
        #endif
    }
}

/// `[FEAT-20]` macOS Live Voice-to-Mac Dictation Receiver.
///
/// - Verifies Accessibility permission before injecting any keystrokes.
/// - Handles interim/final chunk diffing cleanly without duplicating words.
/// - Injects Unicode text into the focused field via `CGEvent` (`keyboardSetUnicodeString`)
///   with rate limiting and automatic stop/cleanup on disconnect.
@MainActor
public final class LiveDictationReceiver: ObservableObject, DroidLinkFeatureModule {
    @Published public var isEnabled: Bool = true
    @Published public private(set) var isReceivingDictation: Bool = false
    @Published public private(set) var accessibilityGranted: Bool = false
    @Published public private(set) var activeSessionId: String?
    @Published public private(set) var liveTranscriptPreview: String = ""
    @Published public private(set) var lastStatusMessage: String?
    @Published public private(set) var chunksProcessed: Int = 0

    public let handledTypes: Set<MessageType> = [
        .voiceDictationStart,
        .voiceDictationChunk,
        .voiceDictationStop
    ]

    public var onDictationStateChanged: ((Bool) -> Void)?

    private let injector: any DictationKeyEventInjector
    private let clockSeconds: @Sendable () -> Double
    private var diffEngine = DictationChunkDiffEngine()
    private var rateLimiter: DictationInjectionRateLimiter

    public init(
        injector: any DictationKeyEventInjector = SystemCGEventDictationInjector(),
        minIntervalSeconds: Double = 0.012,
        maxCharactersPerSecond: Int = 400,
        clockSeconds: @escaping @Sendable () -> Double = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.injector = injector
        self.rateLimiter = DictationInjectionRateLimiter(
            minIntervalSeconds: minIntervalSeconds,
            maxCharactersPerSecond: maxCharactersPerSecond
        )
        self.clockSeconds = clockSeconds
        self.accessibilityGranted = injector.isAccessibilityGranted()
    }

    @discardableResult
    public func refreshAccessibilityStatus() -> Bool {
        let granted = injector.isAccessibilityGranted()
        accessibilityGranted = granted
        return granted
    }

    public func stopAndReset(reason: String = "Stopped") {
        diffEngine.reset()
        rateLimiter.reset()
        let wasReceiving = isReceivingDictation
        isReceivingDictation = false
        activeSessionId = nil
        lastStatusMessage = reason
        if wasReceiving {
            onDictationStateChanged?(false)
        }
    }

    /// Automatically stops active dictation session and clears interim state when peer disconnects.
    public func onDisconnected() {
        stopAndReset(reason: "Dictation stopped on disconnect")
    }

    @discardableResult
    public func processStart(_ payload: VoiceDictationStartPayload) -> Bool {
        guard isEnabled else {
            lastStatusMessage = "Live dictation disabled on Mac"
            return false
        }
        guard refreshAccessibilityStatus() else {
            isReceivingDictation = false
            lastStatusMessage = "Grant Accessibility permission in System Settings to enable Voice-to-Mac dictation"
            return false
        }

        diffEngine.startSession(payload.sessionId)
        rateLimiter.reset()
        activeSessionId = payload.sessionId
        liveTranscriptPreview = ""
        isReceivingDictation = true
        lastStatusMessage = "Listening (\(payload.locale))…"
        onDictationStateChanged?(true)
        return true
    }

    @discardableResult
    public func processChunk(_ payload: VoiceDictationChunkPayload) -> DictationInjectionAction {
        guard isEnabled else { return .none }
        guard refreshAccessibilityStatus() else {
            stopAndReset(reason: "Accessibility permission required for Voice-to-Mac dictation")
            return .none
        }

        if !isReceivingDictation {
            isReceivingDictation = true
            activeSessionId = payload.sessionId
            onDictationStateChanged?(true)
        }

        var candidateEngine = diffEngine
        let action = candidateEngine.processChunk(
            sessionId: payload.sessionId,
            seq: payload.seq,
            text: payload.text,
            isFinal: payload.isFinal
        )
        let sanitizedPreview = DictationChunkDiffEngine.sanitize(payload.text)
        if !sanitizedPreview.isEmpty {
            liveTranscriptPreview = sanitizedPreview
        }
        guard !action.isNoOp else {
            diffEngine = candidateEngine
            return .none
        }

        let mutationCost = action.backspaceCount + action.textToInsert.count
        let now = clockSeconds()
        // Final chunks always commit; rate-limited interim chunks are skipped without mutating diffEngine
        // so the diff buffer stays strictly synchronized with the focused macOS text field.
        if !payload.isFinal && !rateLimiter.shouldAllow(characterCount: mutationCost, nowSeconds: now) {
            return .none
        }

        diffEngine = candidateEngine
        apply(action)
        chunksProcessed += 1
        return action
    }

    @discardableResult
    public func processStop(_ payload: VoiceDictationStopPayload) -> DictationInjectionAction {
        let action = diffEngine.finalizeSession(sessionId: payload.sessionId, finalText: payload.finalText)
        if !action.isNoOp && isEnabled && refreshAccessibilityStatus() {
            apply(action)
            chunksProcessed += 1
        }
        let wasReceiving = isReceivingDictation
        isReceivingDictation = false
        activeSessionId = nil
        rateLimiter.reset()
        lastStatusMessage = payload.reason ?? "Dictation ended"
        if wasReceiving {
            onDictationStateChanged?(false)
        }
        return action
    }

    public func handle(envelope: RawWireEnvelope) async {
        switch envelope.type {
        case .voiceDictationStart:
            if let payload = try? envelope.decodePayload(VoiceDictationStartPayload.self) {
                _ = processStart(payload)
            }

        case .voiceDictationChunk:
            if let payload = try? envelope.decodePayload(VoiceDictationChunkPayload.self) {
                _ = processChunk(payload)
            }

        case .voiceDictationStop:
            if let payload = try? envelope.decodePayload(VoiceDictationStopPayload.self) {
                _ = processStop(payload)
            }

        default:
            break
        }
    }

    private func apply(_ action: DictationInjectionAction) {
        if action.backspaceCount > 0 {
            injector.sendBackspaces(count: action.backspaceCount)
        }
        if !action.textToInsert.isEmpty {
            injector.insertUnicodeText(action.textToInsert)
        }
    }
}
