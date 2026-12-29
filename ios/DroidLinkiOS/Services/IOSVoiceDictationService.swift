// Built with DroidLink by Vaibhav Tripathi.

import Combine
import DroidLinkCore
import Foundation

#if os(iOS) && canImport(Speech) && canImport(AVFoundation)
import AVFoundation
import Speech

public enum IOSDictationStatus: Equatable, Sendable {
    case idle
    case listening
    case unavailableOffline
    case permissionDenied
    case error(String)
}

public enum IOSDictationTextSanitizer {
    public static let maxChunkChars: Int = 4096

    public static func sanitize(_ raw: String) -> String {
        guard !raw.isEmpty else { return "" }
        let normalized = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var scalars = String.UnicodeScalarView()
        scalars.reserveCapacity(min(normalized.unicodeScalars.count, maxChunkChars))
        for scalar in normalized.unicodeScalars {
            let v = scalar.value
            if v == 0x09 || v == 0x0A || (v >= 0x20 && v != 0x7F) {
                scalars.append(scalar)
                if scalars.count >= maxChunkChars { break }
            }
        }
        return String(scalars)
    }
}

/// `[FEAT-20]` iOS Voice-to-Mac Live Dictation Service.
///
/// Uses `SFSpeechRecognizer` with `requiresOnDeviceRecognition = true` (zero cloud upload).
/// If on-device speech recognition is unavailable for the selected locale, surfaces an explicit
/// offline-unavailable message instead of falling back to cloud recognition.
@MainActor
public final class IOSVoiceDictationService: ObservableObject {
    @Published public private(set) var status: IOSDictationStatus = .idle
    @Published public private(set) var isListening: Bool = false
    @Published public private(set) var onDeviceAvailable: Bool = false
    @Published public private(set) var interimTranscript: String = ""
    @Published public private(set) var lastFinalTranscript: String = ""
    @Published public private(set) var statusMessage: String = "Ready for on-device dictation"

    private weak var router: DroidLinkTransportRouter?
    private var activeSessionId: String?
    private var activeTargetDeviceId: String?
    private var activeLocaleId: String = Locale.current.identifier
    private var nextSeq: Int = 0
    private var lastEmittedInterim: String = ""
    private var lastEmittedFinal: String = ""

    private var speechRecognizer: SFSpeechRecognizer?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var audioEngine: AVAudioEngine?

    public init() {
        let initialRecognizer = SFSpeechRecognizer(locale: Locale.current)
        self.onDeviceAvailable = initialRecognizer?.supportsOnDeviceRecognition ?? false
    }

    public func attach(router: DroidLinkTransportRouter) {
        self.router = router
    }

    public func refreshOnDeviceSupport(locale: Locale = .current) -> Bool {
        let supported = SFSpeechRecognizer(locale: locale)?.supportsOnDeviceRecognition ?? false
        onDeviceAvailable = supported
        return supported
    }

    public func startDictation(
        locale: Locale = .current,
        targetDeviceId: String? = nil
    ) async {
        guard !isListening else { return }

        let speechAuthorized = await requestSpeechAuthorization()
        guard speechAuthorized else {
            status = .permissionDenied
            isListening = false
            statusMessage = "Speech Recognition permission is required for Voice-to-Mac dictation."
            return
        }

        let micAuthorized = await requestMicrophoneAuthorization()
        guard micAuthorized else {
            status = .permissionDenied
            isListening = false
            statusMessage = "Microphone permission is required for Voice-to-Mac dictation."
            return
        }

        guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.isAvailable else {
            onDeviceAvailable = false
            status = .unavailableOffline
            isListening = false
            statusMessage = "Speech recognizer is currently unavailable on this iPhone."
            return
        }

        guard recognizer.supportsOnDeviceRecognition else {
            onDeviceAvailable = false
            status = .unavailableOffline
            isListening = false
            statusMessage = "On-device speech recognition is unavailable for \(locale.identifier) (cloud upload disabled for privacy)."
            return
        }

        onDeviceAvailable = true
        let sessionId = UUID().uuidString
        activeSessionId = sessionId
        activeTargetDeviceId = targetDeviceId
        activeLocaleId = locale.identifier
        nextSeq = 0
        lastEmittedInterim = ""
        lastEmittedFinal = ""
        interimTranscript = ""
        speechRecognizer = recognizer

        let startPayload = VoiceDictationStartPayload(
            sessionId: sessionId,
            locale: activeLocaleId,
            autoPunctuate: true,
            insertMode: "type_active_field"
        )
        try? await router?.send(
            type: .voiceDictationStart,
            payload: startPayload,
            toDeviceId: targetDeviceId
        )

        do {
            try beginOnDeviceAudioRecognition(sessionId: sessionId, recognizer: recognizer)
            status = .listening
            isListening = true
            statusMessage = "Listening on-device (\(activeLocaleId))…"
        } catch {
            teardownAudioAndRecognition()
            activeSessionId = nil
            status = .error(error.localizedDescription)
            isListening = false
            statusMessage = "Could not start on-device dictation: \(error.localizedDescription)"
            let stopPayload = VoiceDictationStopPayload(
                sessionId: sessionId,
                finalText: nil,
                reason: "audio_engine_error"
            )
            try? await router?.send(
                type: .voiceDictationStop,
                payload: stopPayload,
                toDeviceId: targetDeviceId
            )
        }
    }

    public func stopDictation(reason: String = "user_stopped") {
        let sessionId = activeSessionId
        let targetId = activeTargetDeviceId
        let finalSnapshot = lastEmittedFinal.isEmpty ? nil : lastEmittedFinal

        teardownAudioAndRecognition()
        activeSessionId = nil
        activeTargetDeviceId = nil
        isListening = false
        interimTranscript = ""
        lastEmittedInterim = ""
        if status == .listening {
            status = .idle
            statusMessage = "Dictation stopped"
        }

        if let sessionId {
            let payload = VoiceDictationStopPayload(
                sessionId: sessionId,
                finalText: finalSnapshot,
                reason: reason
            )
            Task { [weak self] in
                try? await self?.router?.send(
                    type: .voiceDictationStop,
                    payload: payload,
                    toDeviceId: targetId
                )
            }
        }
    }

    public func onDisconnected() {
        stopDictation(reason: "peer_disconnected")
    }

    // MARK: - Internal Pipeline

    private func beginOnDeviceAudioRecognition(
        sessionId: String,
        recognizer: SFSpeechRecognizer
    ) throws {
        teardownAudioAndRecognition()

        let audioSession = AVAudioSession.sharedInstance()
        try audioSession.setCategory(.record, mode: .measurement, options: [.duckOthers])
        try audioSession.setActive(true, options: .notifyOthersOnDeactivation)

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.requiresOnDeviceRecognition = true
        if #available(iOS 16.0, *) {
            request.addsPunctuation = true
        }
        self.recognitionRequest = request

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let format = inputNode.outputFormat(forBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak request] buffer, _ in
            request?.append(buffer)
        }
        engine.prepare()
        try engine.start()
        self.audioEngine = engine

        recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let transcript = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? false
            let confidence = result?.bestTranscription.segments.last.map { Double($0.confidence) }
            let errorMessage = error?.localizedDescription

            Task { @MainActor [weak self] in
                guard let self, self.activeSessionId == sessionId else { return }
                if let transcript, !transcript.isEmpty {
                    await self.emitRecognizedText(
                        transcript,
                        isFinal: isFinal,
                        confidence: confidence
                    )
                }
                if isFinal {
                    self.stopDictation(reason: "completed")
                } else if let errorMessage {
                    self.status = .error(errorMessage)
                    self.statusMessage = "Dictation interrupted: \(errorMessage)"
                    self.stopDictation(reason: "recognizer_error")
                }
            }
        }
    }

    private func emitRecognizedText(
        _ rawText: String,
        isFinal: Bool,
        confidence: Double?
    ) async {
        guard let sessionId = activeSessionId else { return }
        let sanitized = IOSDictationTextSanitizer.sanitize(rawText)
        guard !sanitized.isEmpty else { return }
        if !isFinal && sanitized == lastEmittedInterim { return }

        nextSeq += 1
        if isFinal {
            lastEmittedInterim = ""
            lastEmittedFinal = sanitized
            interimTranscript = ""
            lastFinalTranscript = sanitized
        } else {
            lastEmittedInterim = sanitized
            interimTranscript = sanitized
        }

        let payload = VoiceDictationChunkPayload(
            sessionId: sessionId,
            seq: nextSeq,
            text: sanitized,
            isFinal: isFinal,
            confidence: confidence,
            locale: activeLocaleId
        )
        try? await router?.send(
            type: .voiceDictationChunk,
            payload: payload,
            toDeviceId: activeTargetDeviceId
        )
    }

    private func teardownAudioAndRecognition() {
        recognitionRequest?.endAudio()
        recognitionTask?.cancel()
        recognitionTask = nil
        recognitionRequest = nil

        if let engine = audioEngine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        audioEngine = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func requestSpeechAuthorization() async -> Bool {
        let current = SFSpeechRecognizer.authorizationStatus()
        if current == .authorized { return true }
        if current != .notDetermined { return false }
        return await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status == .authorized)
            }
        }
    }

    private func requestMicrophoneAuthorization() async -> Bool {
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        if status == .authorized { return true }
        if status != .notDetermined { return false }
        return await AVCaptureDevice.requestAccess(for: .audio)
    }
}
#endif
