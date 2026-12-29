// Built with DroidLink by Vaibhav Tripathi.

import AppKit
import DroidLinkCore
import Foundation
#if canImport(Vision)
import Vision
#endif

/// Structured entities extracted 100% locally from OCR text and QR/barcode payloads (`FEAT-10`).
public struct OcrExtractedEntities: Equatable, Codable, Sendable {
    public let urls: [String]
    public let upiIds: [String]
    public let trackingNumbers: [String]
    public let qrPayloads: [String]

    public init(
        urls: [String] = [],
        upiIds: [String] = [],
        trackingNumbers: [String] = [],
        qrPayloads: [String] = []
    ) {
        self.urls = urls
        self.upiIds = upiIds
        self.trackingNumbers = trackingNumbers
        self.qrPayloads = qrPayloads
    }

    public var isEmpty: Bool {
        urls.isEmpty && upiIds.isEmpty && trackingNumbers.isEmpty && qrPayloads.isEmpty
    }
}

/// Complete on-device OCR extraction result including full text, normalized blocks, and entities.
public struct LocalOcrExtraction: Equatable, Sendable {
    public let fullText: String
    public let blocks: [OcrTextBlockItem]
    public let entities: OcrExtractedEntities
    public let engine: String
    public let latencyMs: Int64

    public init(
        fullText: String,
        blocks: [OcrTextBlockItem] = [],
        entities: OcrExtractedEntities = OcrExtractedEntities(),
        engine: String = "vision",
        latencyMs: Int64 = 0
    ) {
        self.fullText = fullText
        self.blocks = blocks
        self.entities = entities
        self.engine = engine
        self.latencyMs = latencyMs
    }
}

/// Pure, deterministic on-device entity parser extracting URLs, UPI IDs, shipment tracking
/// numbers (UPS, UPU S10/India Post, USPS/FedEx/DHL), and QR payloads with zero cloud calls.
public enum OcrEntityExtractor {
    private static let nonUpiPspHandles: Set<String> = ["localhost", "example", "test", "invalid"]

    public static func extract(from text: String, detectedQrPayloads: [String] = []) -> OcrExtractedEntities {
        var urls: [String] = []
        var upiIds: [String] = []
        var tracking: [String] = []
        var qrPayloads: [String] = []

        func appendUnique(_ value: String, into list: inout [String]) {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !list.contains(trimmed) else { return }
            list.append(trimmed)
        }

        for rawQr in detectedQrPayloads {
            let trimmed = rawQr.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            appendUnique(trimmed, into: &qrPayloads)
            if trimmed.lowercased().hasPrefix("http://") || trimmed.lowercased().hasPrefix("https://") {
                appendUnique(cleanTrailingPunctuation(trimmed), into: &urls)
            }
            if let vpa = extractUpiFromUpiUri(trimmed) {
                appendUnique(vpa, into: &upiIds)
            }
        }

        for match in matches(pattern: #"(?i)\b(?:upi://pay\?[^\s]+|WIFI:[^\s]+|dl2://[^\s]+|droidlink://[^\s]+)"#, in: text) {
            let cleaned = cleanTrailingPunctuation(match)
            appendUnique(cleaned, into: &qrPayloads)
            if let vpa = extractUpiFromUpiUri(cleaned) {
                appendUnique(vpa, into: &upiIds)
            }
        }

        for match in matches(pattern: #"(?i)\b(?:https?://[^\s<>'"()\[\]{}]+|www\.[a-z0-9.-]+\.[a-z]{2,}(?:/[^\s<>'"()\[\]{}]*)?)"#, in: text) {
            let cleaned = cleanTrailingPunctuation(match)
            let normalized = cleaned.lowercased().hasPrefix("www.") ? "https://\(cleaned)" : cleaned
            appendUnique(normalized, into: &urls)
        }

        for capture in captureGroups(pattern: #"(?i)(?<![A-Za-z0-9._%+-])([A-Za-z0-9][A-Za-z0-9._-]{1,63}@[A-Za-z][A-Za-z0-9]{1,31})(?![A-Za-z0-9.])"#, in: text) {
            let lower = capture.text.lowercased()
            let psp = lower.split(separator: "@", maxSplits: 1).last.map(String.init) ?? ""
            if !nonUpiPspHandles.contains(psp) && !isInsideUrl(text: text, range: capture.range) {
                appendUnique(lower, into: &upiIds)
            }
        }

        for m in matches(pattern: #"\b1Z[A-Z0-9]{16}\b"#, in: text) {
            appendUnique(m, into: &tracking)
        }
        for m in matches(pattern: #"\b[A-Z]{2}\d{9}[A-Z]{2}\b"#, in: text) {
            appendUnique(m, into: &tracking)
        }
        for m in matches(pattern: #"\b(?:94|93|92|95)\d{18,20}\b"#, in: text) {
            appendUnique(m, into: &tracking)
        }
        for cap in captureGroups(pattern: #"(?i)\b(?:tracking(?:\s*(?:number|no\.?|id|#))?|awb(?:\s*(?:no\.?|#))?|waybill(?:\s*(?:no\.?|#))?)\s*[:#-]?\s*([A-Z0-9-]{8,26})\b"#, in: text) {
            let code = cap.text.trimmingCharacters(in: CharacterSet(charactersIn: "-")).uppercased()
            if code.count >= 8 && code.contains(where: { $0.isNumber }) {
                appendUnique(code, into: &tracking)
            }
        }

        return OcrExtractedEntities(
            urls: urls,
            upiIds: upiIds,
            trackingNumbers: tracking,
            qrPayloads: qrPayloads
        )
    }

    private static func extractUpiFromUpiUri(_ uri: String) -> String? {
        guard uri.lowercased().hasPrefix("upi://"),
              let qIdx = uri.firstIndex(of: "?") else { return nil }
        let query = uri[uri.index(after: qIdx)...]
        for pair in query.split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1)
            if parts.count == 2 && parts[0].lowercased() == "pa" {
                let value = String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines)
                if value.contains("@") && !(value.split(separator: "@").last?.contains(".") ?? true) {
                    return value.lowercased()
                }
            }
        }
        return nil
    }

    private static func cleanTrailingPunctuation(_ raw: String) -> String {
        let trimChars = CharacterSet(charactersIn: ".,;:!?)]}")
        return raw.trimmingCharacters(in: trimChars)
    }

    private static func isInsideUrl(text: String, range: NSRange) -> Bool {
        let ns = text as NSString
        let start = max(0, range.location - 16)
        let prefix = ns.substring(with: NSRange(location: start, length: range.location - start))
        guard let schemeRange = prefix.range(of: "://") else { return false }
        let afterScheme = prefix[schemeRange.upperBound...]
        return !afterScheme.contains(" ")
    }

    private static func matches(pattern: String, in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).map {
            ns.substring(with: $0.range)
        }
    }

    private static func captureGroups(pattern: String, in text: String) -> [(text: String, range: NSRange)] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { match in
            guard match.numberOfRanges > 1 else { return nil }
            let r = match.range(at: 1)
            guard r.location != NSNotFound else { return nil }
            return (ns.substring(with: r), r)
        }
    }
}

/// `[FEAT-10]` 100% On-Device macOS OCR ("Live Text") backed by Apple `Vision`
/// (`VNRecognizeTextRequest` + `VNDetectBarcodesRequest`) for auto-pushed screenshots
/// and clipboard images — zero cloud calls, zero telemetry.
@MainActor
public final class OnDeviceOcrEngine: ObservableObject, DroidLinkFeatureModule {
    @Published public private(set) var latestExtraction: LocalOcrExtraction?
    @Published public private(set) var isProcessing: Bool = false
    @Published public private(set) var lastError: String?

    public let handledTypes: Set<MessageType> = [
        .ocrRequest,
        .ocrResult
    ]

    private weak var router: DroidLinkTransportRouter?

    public init(router: DroidLinkTransportRouter? = nil) {
        self.router = router
    }

    public func attach(router: DroidLinkTransportRouter) {
        self.router = router
    }

    /// Runs local Vision OCR + QR detection on an image file URL and optionally copies text to clipboard.
    @discardableResult
    public func extractText(fromFileURL url: URL, copyToClipboard: Bool = false) async -> LocalOcrExtraction? {
        guard let data = try? Data(contentsOf: url) else {
            lastError = "Unable to read image at \(url.lastPathComponent)"
            return nil
        }
        return await extractText(fromImageData: data, copyToClipboard: copyToClipboard)
    }

    /// Runs local Vision OCR + QR detection on raw PNG/JPEG/TIFF image bytes.
    @discardableResult
    public func extractText(fromImageData data: Data, copyToClipboard: Bool = false) async -> LocalOcrExtraction? {
        isProcessing = true
        lastError = nil
        defer { isProcessing = false }

        let result = await Self.recognizeLocally(imageData: data)
        latestExtraction = result

        if copyToClipboard, !result.fullText.isEmpty {
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(result.fullText, forType: .string)
        }
        return result
    }

    /// Extracts text from the current macOS clipboard image if present.
    @discardableResult
    public func extractTextFromClipboardImage(copyResultToClipboard: Bool = true) async -> LocalOcrExtraction? {
        let pb = NSPasteboard.general
        if let png = pb.data(forType: .png) {
            return await extractText(fromImageData: png, copyToClipboard: copyResultToClipboard)
        }
        if let tiff = pb.data(forType: .tiff),
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            return await extractText(fromImageData: png, copyToClipboard: copyResultToClipboard)
        }
        lastError = "No image currently on macOS clipboard"
        return nil
    }

    // MARK: - DroidLinkFeatureModule

    public func handle(envelope: RawWireEnvelope) async {
        switch envelope.type {
        case .ocrRequest:
            guard let req = try? envelope.decodePayload(OcrRequestPayload.self) else { return }
            let started = Date()
            guard let b64 = req.imageBase64, let data = Data(base64Encoded: b64) else {
                let errPayload = OcrResultPayload(
                    requestId: req.requestId,
                    fullText: "",
                    engine: "vision",
                    latencyMs: 0,
                    errorMessage: "Missing or invalid imageBase64 payload"
                )
                try? await router?.send(type: .ocrResult, payload: errPayload, toDeviceId: envelope.deviceId)
                return
            }
            let extraction = await Self.recognizeLocally(imageData: data)
            latestExtraction = extraction
            let response = OcrResultPayload(
                requestId: req.requestId,
                fullText: extraction.fullText,
                blocks: extraction.blocks,
                detectedLanguage: req.languageHints.first,
                engine: extraction.engine,
                latencyMs: Int64(Date().timeIntervalSince(started) * 1000)
            )
            try? await router?.send(type: .ocrResult, payload: response, toDeviceId: envelope.deviceId)

        case .ocrResult:
            guard let resp = try? envelope.decodePayload(OcrResultPayload.self) else { return }
            let entities = OcrEntityExtractor.extract(from: resp.fullText)
            latestExtraction = LocalOcrExtraction(
                fullText: resp.fullText,
                blocks: resp.blocks,
                entities: entities,
                engine: resp.engine,
                latencyMs: resp.latencyMs
            )

        default:
            break
        }
    }

    private nonisolated static func recognizeLocally(imageData: Data) async -> LocalOcrExtraction {
        let started = Date()
        return await Task.detached(priority: .userInitiated) {
            #if canImport(Vision)
            guard let nsImage = NSImage(data: imageData),
                  let cgImage = nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                return LocalOcrExtraction(fullText: "", engine: "vision", latencyMs: 0)
            }

            var recognizedLines: [String] = []
            var blocks: [OcrTextBlockItem] = []
            var qrPayloads: [String] = []

            let textRequest = VNRecognizeTextRequest()
            textRequest.recognitionLevel = .accurate
            textRequest.usesLanguageCorrection = true

            let barcodeRequest = VNDetectBarcodesRequest()

            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            try? handler.perform([textRequest, barcodeRequest])

            if let textObservations = textRequest.results {
                for obs in textObservations {
                    guard let best = obs.topCandidates(1).first else { continue }
                    recognizedLines.append(best.string)
                    let box = obs.boundingBox
                    blocks.append(OcrTextBlockItem(
                        text: best.string,
                        confidence: Double(best.confidence),
                        normX: Double(box.origin.x),
                        normY: Double(1.0 - box.origin.y - box.size.height),
                        normWidth: Double(box.size.width),
                        normHeight: Double(box.size.height)
                    ))
                }
            }

            if let barcodeObservations = barcodeRequest.results {
                for barcode in barcodeObservations {
                    if let payload = barcode.payloadStringValue, !payload.isEmpty {
                        qrPayloads.append(payload)
                    }
                }
            }

            let fullText = recognizedLines.joined(separator: "\n")
            let entities = OcrEntityExtractor.extract(from: fullText, detectedQrPayloads: qrPayloads)
            let elapsed = Int64(Date().timeIntervalSince(started) * 1000)
            return LocalOcrExtraction(
                fullText: fullText,
                blocks: blocks,
                entities: entities,
                engine: "vision",
                latencyMs: max(0, elapsed)
            )
            #else
            return LocalOcrExtraction(fullText: "", engine: "unavailable", latencyMs: 0)
            #endif
        }.value
    }
}
